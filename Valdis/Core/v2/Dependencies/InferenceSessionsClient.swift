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
            _ connectionId: UUID?,
            _ body: @Sendable @escaping (LlmSession) async throws -> Void
        ) async throws -> Void
    var runInference: @Sendable (_ command: InferenceCommand) async throws -> Void
    var cancelInference: @Sendable (_ cancellation: InferenceCancellation) async throws -> Void
    var eventsStream: @Sendable (_ capability: Capability, _ connectionId: UUID?) -> AsyncStream<LlmSessionEvent>
    var addBeforeDisconnectHook:
        @Sendable (
            _ capability: Capability,
            _ connectionId: UUID?,
            _ handler: @Sendable @escaping () async -> Void
        ) async -> DisconnectHookToken?
    var removeBeforeDisconnectHook: @Sendable (_ token: DisconnectHookToken) async -> Void
}

extension InferenceSessionsClient {
    static let noop = Self(
        current: { _ in nil },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        withSession: { _, _, _ in },
        runInference: { _ in },
        cancelInference: { _ in },
        eventsStream: { _, _ in AsyncStream { $0.finish() } },
        addBeforeDisconnectHook: { _, _, _ in nil },
        removeBeforeDisconnectHook: { _ in }
    )

    func observe(_ capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        observeStream(capability, replayCurrent)
    }

    func events(_ capability: Capability, connectionId: UUID? = nil) -> AsyncStream<LlmSessionEvent> {
        eventsStream(capability, connectionId)
    }

    func withActiveSession(
        capability: Capability,
        connectionId: UUID? = nil,
        _ body: @Sendable @escaping (LlmSession) async throws -> Void
    ) async throws {
        try await withSession(capability, connectionId, body)
    }

    func withActiveSession<R: Sendable>(
        capability: Capability,
        connectionId: UUID? = nil,
        _ body: @Sendable @escaping (LlmSession) async throws -> R
    ) async throws -> R {
        let box = InferenceSessionResultBox<R>()
        try await withSession(capability, connectionId) { session in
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
            return AsyncStream { continuation in continuation.finish() }
        },
        withSession: { capability, _, _ in
            XCTFail("InferenceSessionsClient.withActiveSession(\(capability)) is unimplemented")
        },
        runInference: { _ in
            XCTFail("InferenceSessionsClient.runInference is unimplemented")
        },
        cancelInference: { _ in
            XCTFail("InferenceSessionsClient.cancelInference is unimplemented")
        },
        eventsStream: { capability, _ in
            XCTFail("InferenceSessionsClient.events(\(capability)) is unimplemented")
            return AsyncStream { continuation in continuation.finish() }
        },
        addBeforeDisconnectHook: { capability, _, _ in
            XCTFail("InferenceSessionsClient.addBeforeDisconnectHook(\(capability)) is unimplemented")
            return nil
        },
        removeBeforeDisconnectHook: { _ in
            XCTFail("InferenceSessionsClient.removeBeforeDisconnectHook is unimplemented")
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
            withSession: { capability, connectionId, body in
                try await implementation.withSession(
                    capability: capability,
                    connectionId: connectionId,
                    body: body
                )
            },
            runInference: { command in
                try await implementation.run(command: command)
            },
            cancelInference: { cancellation in
                try await implementation.cancel(cancellation: cancellation)
            },
            eventsStream: { capability, connectionId in
                implementation.events(
                    capability: capability,
                    connectionId: connectionId
                )
            },
            addBeforeDisconnectHook: { capability, connectionId, handler in
                await implementation.addBeforeDisconnectHook(
                    capability: capability,
                    connectionId: connectionId,
                    handler: handler
                )
            },
            removeBeforeDisconnectHook: { token in
                await capabilitySessions.removeBeforeDisconnectHook(token)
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
            connectionId: UUID?,
            body: @Sendable @escaping (LlmSession) async throws -> Void
        ) async throws {
            guard capability == .llm else {
                throw InferenceSessionsError.unsupportedCapability(capability)
            }

            let box = InferenceSessionResultBox<Void>()
            await capabilitySessions.withLlmSession(connectionId) { session in
                await box.run {
                    try await body(session)
                }
            }
            _ = try await box.resolve(capability: capability)
        }

        func run(command: InferenceCommand) async throws {
            try validate(state: command.sessionState)
            try await withSession(
                capability: command.sessionState.capability,
                connectionId: command.sessionState.connectionId
            ) { session in
                try await session.createResponse(command.request)
            }
        }

        func cancel(cancellation: InferenceCancellation) async throws {
            try validate(state: cancellation.sessionState)
            try await withSession(
                capability: cancellation.sessionState.capability,
                connectionId: cancellation.sessionState.connectionId
            ) { session in
                try await session.cancelResponse(
                    LlmResponseCancellation(
                        conversationID: cancellation.conversationID,
                        responseID: cancellation.responseID
                    )
                )
            }
        }

        func events(
            capability: Capability,
            connectionId: UUID?
        ) -> AsyncStream<LlmSessionEvent> {
            guard capability == .llm else {
                return AsyncStream { continuation in continuation.finish() }
            }

            return AsyncStream { continuation in
                let flag = InvocationFlag()
                let task = Task {
                    await capabilitySessions.withLlmSession(connectionId) { session in
                        await flag.markInvoked()
                        let stream = await session.events()
                        for await event in stream {
                            guard Task.isCancelled == false else { return }
                            continuation.yield(event)
                        }
                        continuation.finish()
                    }

                    let didInvoke = await flag.wasInvoked()
                    if didInvoke == false {
                        continuation.finish()
                    }
                }

                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }

        func addBeforeDisconnectHook(
            capability: Capability,
            connectionId: UUID?,
            handler: @Sendable @escaping () async -> Void
        ) async -> DisconnectHookToken? {
            let token = await capabilitySessions.addBeforeDisconnectHook(capability, handler)
            guard let token else { return nil }
            if let connectionId, token.connectionId != connectionId {
                await capabilitySessions.removeBeforeDisconnectHook(token)
                logger.debug(
                    "Discarded disconnect hook due to connection mismatch",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "expected": .string(connectionId.uuidString),
                        "actual": .string(token.connectionId.uuidString)
                    ]
                )
                return nil
            }
            return token
        }

        func validate(state: SessionState) throws {
            guard state.capability == .llm else {
                throw InferenceSessionsError.unsupportedCapability(state.capability)
            }

            guard let provider = state.provider else {
                throw InferenceSessionsError.providerUnavailable(state.capability)
            }

            guard state.phase == .connected else {
                throw InferenceSessionsError.sessionNotConnected(state.capability)
            }

            if provider.requiresConnection && state.connectionId == nil {
                throw InferenceSessionsError.sessionUnavailable(state.capability)
            }
        }
    }
}

private actor InvocationFlag {
    private var invoked = false

    func markInvoked() {
        invoked = true
    }

    func wasInvoked() -> Bool {
        invoked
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
