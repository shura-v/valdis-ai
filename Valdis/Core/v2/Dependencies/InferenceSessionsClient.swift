import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct InferenceSessionsClient: Sendable {
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>
    var withSession:
        @Sendable (
            _ capability: Capability,
            _ body: @Sendable @escaping (LlmSession, SessionState) async throws -> Void
        ) async throws -> Void
    var runInferenceEvents: @Sendable (_ command: InferenceCommand) async throws -> AsyncStream<InferenceEvent>
    var resumeInferenceEvents: @Sendable (_ command: InferenceResumeCommand) async throws -> AsyncStream<InferenceEvent>
    var cancelInference: @Sendable (_ cancellation: InferenceCancellation) async throws -> Void

    init(
        current: @escaping @Sendable (_ capability: Capability) async -> SessionState? = { _ in nil },
        observeStream: @escaping @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState> = { _, _ in
            AsyncStream<SessionState> { $0.finish() }
        },
        withSession: @escaping @Sendable (
            _ capability: Capability,
            _ body: @Sendable @escaping (LlmSession, SessionState) async throws -> Void
        ) async throws -> Void = { _, _ in },
        runInferenceEvents: @escaping @Sendable (_ command: InferenceCommand) async throws -> AsyncStream<InferenceEvent> = { _ in
            throw AppError.localLlmSessionUnavailable(capability: .llm)
        },
        resumeInferenceEvents: @escaping @Sendable (_ command: InferenceResumeCommand) async throws -> AsyncStream<InferenceEvent> = { _ in
            throw AppError.localLlmSessionUnavailable(capability: .llm)
        },
        cancelInference: @escaping @Sendable (_ cancellation: InferenceCancellation) async throws -> Void = { _ in }
    ) {
        self.current = current
        self.observeStream = observeStream
        self.withSession = withSession
        self.runInferenceEvents = runInferenceEvents
        self.resumeInferenceEvents = resumeInferenceEvents
        self.cancelInference = cancelInference
    }
}

extension InferenceSessionsClient {
    static let noop = Self(
        current: { _ in nil },
        observeStream: { _, _ in AsyncStream<SessionState> { $0.finish() } },
        withSession: { _, _ in },
        cancelInference: { _ in }
    )

    func observe(_ capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        observeStream(capability, replayCurrent)
    }

    func withActiveSession(
        capability: Capability,
        _ body: @Sendable @escaping (SessionState) async throws -> Void
    ) async throws {
        try await withSession(capability) { _, state in
            try await body(state)
        }
    }

    func withActiveSession<R: Sendable>(
        capability: Capability,
        _ body: @Sendable @escaping (SessionState) async throws -> R
    ) async throws -> R {
        let box = InferenceSessionResultBox<R>()
        try await withSession(capability) { _, state in
            await box.run {
                try await body(state)
            }
        }
        let fallbackState = await current(capability)
        return try await box.resolve(capability: capability, fallbackState: fallbackState)
    }

    func withActiveLlmSession(
        capability: Capability,
        _ body: @Sendable @escaping (LlmSession) async throws -> Void
    ) async throws {
        try await withSession(capability) { session, _ in
            try await body(session)
        }
    }

    func withActiveLlmSession<R: Sendable>(
        capability: Capability,
        _ body: @Sendable @escaping (LlmSession) async throws -> R
    ) async throws -> R {
        let box = InferenceSessionResultBox<R>()
        try await withSession(capability) { session, _ in
            await box.run {
                try await body(session)
            }
        }
        let fallbackState = await current(capability)
        return try await box.resolve(capability: capability, fallbackState: fallbackState)
    }
}

extension InferenceSessionsClient {
    static let unimplemented = Self(
        current: { capability in
            XCTFail("InferenceSessionsClient.current(\(capability)) is unimplemented")
            return nil
        },
        observeStream: { capability, _ in
            XCTFail("InferenceSessionsClient.observe(\(capability)) is unimplemented")
            return AsyncStream<SessionState> { continuation in continuation.finish() }
        },
        withSession: { capability, _ in
            XCTFail("InferenceSessionsClient.withSession(\(capability)) is unimplemented")
            throw AppError.localLlmSessionUnavailable(capability: capability)
        },
        runInferenceEvents: { _ in
            XCTFail("InferenceSessionsClient.runInferenceEvents is unimplemented")
            throw AppError.localLlmSessionUnavailable(capability: .llm)
        },
        resumeInferenceEvents: { _ in
            XCTFail("InferenceSessionsClient.resumeInferenceEvents is unimplemented")
            throw AppError.localLlmSessionUnavailable(capability: .llm)
        },
        cancelInference: { _ in
            XCTFail("InferenceSessionsClient.cancelInference is unimplemented")
        }
    )

    static func live(
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger = Logger(label: "InferenceSessionsClient")
    ) -> Self {
        let implementation = Implementation(
            capabilitySessions: capabilitySessions,
            logger: logger
        )

        return Self(
            current: { capability in
                await capabilitySessions.current(capability)
            },
            observeStream: { capability, replay in
                capabilitySessions.observe(capability, replayCurrent: replay)
            },
            withSession: { capability, body in
                try await implementation.withSession(
                    capability: capability,
                    body: body
                )
            },
            runInferenceEvents: { command in
                try await implementation.runEvents(command: command)
            },
            resumeInferenceEvents: { command in
                try await implementation.resumeEvents(command: command)
            },
            cancelInference: { cancellation in
                try await implementation.cancel(cancellation: cancellation)
            }
        )
    }
}

private extension InferenceSessionsClient {
    struct Implementation {
        let capabilitySessions: CapabilitySessionsClient
        let logger: Logger

        func withSession(
            capability: Capability,
            fallbackState: SessionState? = nil,
            body: @Sendable @escaping (LlmSession, SessionState) async throws -> Void
        ) async throws {
            guard capability == .llm else {
                throw AppError.inferenceUnsupportedCapability(capability)
            }

            do {
                try await capabilitySessions.withLlmSession { session, state in
                    try validate(state: state)
                    try await body(session, state)
                }
            } catch let registryError as CapabilitySessionRegistryError {
                logger.warning(
                    "Failed to acquire LLM session",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "error": .string(String(describing: registryError))
                    ]
                )
                let currentState = await capabilitySessions.current(capability)
                let state = currentState ?? fallbackState
                if let state {
                    if let provider = state.provider {
                        if provider.conversationAuthority.isServerBacked {
                            throw AppError.remoteLlmSessionUnavailable(
                                provider: provider,
                                phase: state.phase,
                                failure: state.failure?.appError
                            )
                        }
                        throw AppError.localLlmSessionUnavailable(capability: capability)
                    }
                    throw AppError.llmProviderUnavailable(capability: capability)
                }
                throw AppError.localLlmSessionUnavailable(capability: capability)
            }
        }

        func runEvents(command: InferenceCommand) async throws -> AsyncStream<InferenceEvent> {
            try validate(state: command.sessionState)
            return try await withActiveEventsSession(
                command.sessionState.capability,
                fallbackState: command.sessionState
            ) { session, state in
                try validate(state: state)
                return try await session.createResponseEvents(command.request)
            }
        }

        func resumeEvents(command: InferenceResumeCommand) async throws -> AsyncStream<InferenceEvent> {
            try validate(state: command.sessionState)
            return try await withActiveEventsSession(
                command.sessionState.capability,
                fallbackState: command.sessionState
            ) { session, state in
                try validate(state: state)
                return try await session.resumeResponseEvents(command.request)
            }
        }

        func cancel(cancellation: InferenceCancellation) async throws {
            try validate(state: cancellation.sessionState)
            try await withSession(
                capability: cancellation.sessionState.capability,
                fallbackState: cancellation.sessionState
            ) { session, state in
                try validate(state: state)
                try await session.cancelResponse(
                    LlmResponseCancellation(
                        conversationID: cancellation.conversationID,
                        responseID: cancellation.responseID
                    )
                )
            }
        }

        func validate(state: SessionState) throws {
            guard state.capability == .llm else {
                throw AppError.inferenceUnsupportedCapability(state.capability)
            }

            guard state.provider != nil else {
                throw AppError.llmProviderUnavailable(capability: state.capability)
            }

            guard state.phase == .connected else {
                guard let provider = state.provider else {
                    throw AppError.llmProviderUnavailable(capability: state.capability)
                }
                if provider.conversationAuthority.isServerBacked {
                    throw AppError.remoteLlmSessionNotConnected(
                        provider: provider,
                        phase: state.phase,
                        failure: state.failure?.appError
                    )
                }
                throw AppError.localLlmSessionNotConnected(
                    capability: state.capability,
                    phase: state.phase
                )
            }

        }

        private func withActiveEventsSession(
            _ capability: Capability,
            fallbackState: SessionState? = nil,
            body: @Sendable @escaping (LlmSession, SessionState) async throws -> AsyncStream<InferenceEvent>
        ) async throws -> AsyncStream<InferenceEvent> {
            let box = InferenceSessionResultBox<AsyncStream<InferenceEvent>>()
            try await withSession(capability: capability, fallbackState: fallbackState) { session, state in
                await box.run {
                    try await body(session, state)
                }
            }
            return try await box.resolve(capability: capability, fallbackState: fallbackState)
        }
    }
}

actor InferenceSessionResultBox<R: Sendable> {
    private var value: R?
    private var error: Error?
    private var invoked = false

    func run(_ operation: @Sendable @escaping () async throws -> R) async {
        invoked = true
        do {
            value = try await operation()
        } catch {
            self.error = error
        }
    }

    func resolve(
        capability: Capability,
        fallbackState: SessionState? = nil
    ) throws -> R {
        guard invoked else {
            if let fallbackState {
                if let provider = fallbackState.provider {
                    if provider.conversationAuthority.isServerBacked {
                        throw AppError.remoteLlmSessionUnavailable(
                            provider: provider,
                            phase: fallbackState.phase,
                            failure: fallbackState.failure?.appError
                        )
                    }
                    throw AppError.localLlmSessionUnavailable(capability: capability)
                }
                throw AppError.llmProviderUnavailable(capability: capability)
            }
            throw AppError.localLlmSessionUnavailable(capability: capability)
        }
        if let error {
            throw error
        }
        guard let value else {
            fatalError("Session operation completed without producing a result")
        }
        return value
    }
}

extension AppError {
    static func inferenceUnsupportedCapability(_ capability: Capability) -> AppError {
        AppError(
            code: .provider(.capabilityUnavailable),
            context: nil,
            details: AppErrorDetails([
                "inference_session_error": "unsupported_capability",
                "capability": capability.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 0,
                description: "Capability \(capability.rawValue) is not supported by InferenceSessionsClient."
            )
        )
    }

    static func localLlmSessionUnavailable(capability: Capability) -> AppError {
        AppError(
            code: .provider(.sessionUnavailable),
            context: nil,
            details: AppErrorDetails([
                "llm_session_error": "session_unavailable",
                "capability": capability.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 1,
                description: "Session for capability \(capability.rawValue) is unavailable."
            )
        )
    }

    static func localLlmSessionNotConnected(
        capability: Capability,
        phase: SessionPhase
    ) -> AppError {
        AppError(
            code: .provider(.sessionNotConnected),
            context: nil,
            details: AppErrorDetails([
                "llm_session_error": "session_not_connected",
                "capability": capability.rawValue,
                "session_phase": phase.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 4,
                description: "Session for capability \(capability.rawValue) is not connected."
            )
        )
    }

    static func remoteLlmSessionUnavailable(
        provider: ProviderSnapshot,
        phase: SessionPhase,
        failure: AppError?
    ) -> AppError {
        if let failure, failure.code.isRecoverableSessionIssue {
            return failure
        }
        return AppError(
            code: .realtime(.sessionUnavailable),
            context: nil,
            details: AppErrorDetails([
                "llm_session_error": "session_unavailable",
                "capability": provider.capability.rawValue,
                "provider_kind": provider.kind.rawValue,
                "session_phase": phase.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 2,
                description: "Session for capability \(provider.capability.rawValue) is unavailable."
            )
        )
    }

    static func remoteLlmSessionNotConnected(
        provider: ProviderSnapshot,
        phase: SessionPhase,
        failure: AppError?
    ) -> AppError {
        if let failure, failure.code.isRecoverableSessionIssue {
            return failure
        }
        return AppError(
            code: .realtime(.sessionUnavailable),
            context: nil,
            details: AppErrorDetails([
                "llm_session_error": "session_not_connected",
                "capability": provider.capability.rawValue,
                "provider_kind": provider.kind.rawValue,
                "session_phase": phase.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 3,
                description: "Session for capability \(provider.capability.rawValue) is not connected."
            )
        )
    }

    static func remoteLlmSessionProviderMismatch(
        provider: ProviderSnapshot
    ) -> AppError {
        AppError(
            code: .realtime(.sessionProviderMismatch),
            context: nil,
            details: AppErrorDetails([
                "llm_session_error": "session_provider_mismatch",
                "capability": provider.capability.rawValue,
                "provider_kind": provider.kind.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 5,
                description: "Active session provider does not match the expected provider."
            )
        )
    }

    static func llmProviderUnavailable(capability: Capability) -> AppError {
        AppError(
            code: .provider(.unavailable),
            context: nil,
            details: AppErrorDetails([
                "llm_session_error": "provider_unavailable",
                "capability": capability.rawValue
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.InferenceSessionsClient",
                code: 6,
                description: "Provider for capability \(capability.rawValue) is unavailable."
            )
        )
    }

    static func inferenceSessionUnavailable(
        _ state: SessionState?,
        capability: Capability
    ) -> AppError {
        if let state, let provider = state.provider {
            if provider.conversationAuthority.isServerBacked {
                return remoteLlmSessionUnavailable(
                    provider: provider,
                    phase: state.phase,
                    failure: state.failure?.appError
                )
            }
            return localLlmSessionUnavailable(capability: capability)
        }
        if let state, state.provider == nil {
            return llmProviderUnavailable(capability: capability)
        }
        return localLlmSessionUnavailable(capability: capability)
    }

    static func inferenceSessionNotConnected(_ state: SessionState) -> AppError {
        guard let provider = state.provider else {
            return llmProviderUnavailable(capability: state.capability)
        }
        if provider.conversationAuthority.isServerBacked {
            return remoteLlmSessionNotConnected(
                provider: provider,
                phase: state.phase,
                failure: state.failure?.appError
            )
        }
        return localLlmSessionNotConnected(
            capability: state.capability,
            phase: state.phase
        )
    }
}

struct InferenceCommand: Sendable, Equatable {
    var sessionState: SessionState
    var request: LlmInferenceRequest

    init(sessionState: SessionState, request: LlmInferenceRequest) {
        self.sessionState = sessionState
        self.request = request
    }
}

struct InferenceResumeCommand: Sendable, Equatable {
    var sessionState: SessionState
    var request: LlmResponseResumeRequest

    init(sessionState: SessionState, request: LlmResponseResumeRequest) {
        self.sessionState = sessionState
        self.request = request
    }
}

struct InferenceCancellation: Sendable, Equatable {
    var sessionState: SessionState
    var conversationID: UUID
    var responseID: UUID

    init(sessionState: SessionState, conversationID: UUID, responseID: UUID) {
        self.sessionState = sessionState
        self.conversationID = conversationID
        self.responseID = responseID
    }
}

private enum InferenceSessionsClientKey: DependencyKey {
    static let liveValue = InferenceSessionsClient.unimplemented
    static let testValue = InferenceSessionsClient.unimplemented
    static let previewValue = InferenceSessionsClient.unimplemented
}

extension DependencyValues {
    var inferenceSessions: InferenceSessionsClient {
        get { self[InferenceSessionsClientKey.self] }
        set { self[InferenceSessionsClientKey.self] = newValue }
    }
}
