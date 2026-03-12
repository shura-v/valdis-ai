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
            throw InferenceSessionsError.sessionUnavailable(.llm)
        },
        resumeInferenceEvents: @escaping @Sendable (_ command: InferenceResumeCommand) async throws -> AsyncStream<InferenceEvent> = { _ in
            throw InferenceSessionsError.sessionUnavailable(.llm)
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
        return try await box.resolve(capability: capability)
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
        return try await box.resolve(capability: capability)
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
            throw InferenceSessionsError.sessionUnavailable(capability)
        },
        runInferenceEvents: { _ in
            XCTFail("InferenceSessionsClient.runInferenceEvents is unimplemented")
            throw InferenceSessionsError.sessionUnavailable(.llm)
        },
        resumeInferenceEvents: { _ in
            XCTFail("InferenceSessionsClient.resumeInferenceEvents is unimplemented")
            throw InferenceSessionsError.sessionUnavailable(.llm)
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
            body: @Sendable @escaping (LlmSession, SessionState) async throws -> Void
        ) async throws {
            guard capability == .llm else {
                throw InferenceSessionsError.unsupportedCapability(capability)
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
                throw InferenceSessionsError.sessionUnavailable(capability)
            }
        }

        func runEvents(command: InferenceCommand) async throws -> AsyncStream<InferenceEvent> {
            try validate(state: command.sessionState)
            return try await withActiveEventsSession(command.sessionState.capability) { session, state in
                try validate(state: state)
                return try await session.createResponseEvents(command.request)
            }
        }

        func resumeEvents(command: InferenceResumeCommand) async throws -> AsyncStream<InferenceEvent> {
            try validate(state: command.sessionState)
            return try await withActiveEventsSession(command.sessionState.capability) { session, state in
                try validate(state: state)
                return try await session.resumeResponseEvents(command.request)
            }
        }

        func cancel(cancellation: InferenceCancellation) async throws {
            try validate(state: cancellation.sessionState)
            try await withSession(
                capability: cancellation.sessionState.capability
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
                throw InferenceSessionsError.unsupportedCapability(state.capability)
            }

            guard state.provider != nil else {
                throw InferenceSessionsError.providerUnavailable(state.capability)
            }

            guard state.phase == .connected else {
                throw InferenceSessionsError.sessionNotConnected(state.capability)
            }

        }

        private func withActiveEventsSession(
            _ capability: Capability,
            body: @Sendable @escaping (LlmSession, SessionState) async throws -> AsyncStream<InferenceEvent>
        ) async throws -> AsyncStream<InferenceEvent> {
            let box = InferenceSessionResultBox<AsyncStream<InferenceEvent>>()
            try await withSession(capability: capability) { session, state in
                await box.run {
                    try await body(session, state)
                }
            }
            return try await box.resolve(capability: capability)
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

    func resolve(capability: Capability) throws -> R {
        guard invoked else {
            throw InferenceSessionsError.sessionUnavailable(capability)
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

enum InferenceSessionsError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedCapability(Capability)
    case sessionUnavailable(Capability)
    case sessionNotConnected(Capability)
    case providerUnavailable(Capability)

    var errorDescription: String? {
        switch self {
        case let .unsupportedCapability(capability):
            return "Capability \(capability.rawValue) is not supported by InferenceSessionsClient."
        case let .sessionUnavailable(capability):
            return "Session for capability \(capability.rawValue) is unavailable."
        case let .sessionNotConnected(capability):
            return "Session for capability \(capability.rawValue) is not connected."
        case let .providerUnavailable(capability):
            return "Provider for capability \(capability.rawValue) is unavailable."
        }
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
