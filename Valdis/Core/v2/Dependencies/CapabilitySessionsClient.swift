import Dependencies
import Foundation
import IssueReporting

struct CapabilitySessionsClient: Sendable {
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>
    var observeHistory: @Sendable (_ replayCurrent: Bool) -> AsyncStream<SessionState>
    var withLlmSession:
        @Sendable (_ body: @Sendable (LlmSession, SessionState) async throws -> Void) async throws -> Void
    var withSttSession:
        @Sendable (_ body: @Sendable (SttSession, SessionState) async throws -> Void) async throws -> Void
    var withTtsSession:
        @Sendable (_ body: @Sendable (TtsSession, SessionState) async throws -> Void) async throws -> Void
    var ttsSupportsPause: @Sendable () async -> Bool
    var prewarmTtsForAudioInteraction: @Sendable () async -> Void
    var withHistorySession: @Sendable (_ body: @Sendable (HistorySession) async -> Void) async -> Void
    var historySessionSnapshot: @Sendable () async -> HistorySession?
    var updateInventory: @Sendable (_ capability: Capability, _ inventory: [CapabilityInventoryItem]) async -> Void
    var refreshInventory: @Sendable (_ capability: Capability) async -> Void
    var refreshSttHealth: @Sendable () async -> Void
    var ensurePersistentConnections: @Sendable () async -> Void

    init(
        current: @escaping @Sendable (_ capability: Capability) async -> SessionState?,
        observeStream: @escaping @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>,
        observeHistory: @escaping @Sendable (_ replayCurrent: Bool) -> AsyncStream<SessionState>,
        withLlmSession: @escaping @Sendable (_ body: @Sendable (LlmSession, SessionState) async throws -> Void) async throws -> Void,
        withSttSession: @escaping @Sendable (_ body: @Sendable (SttSession, SessionState) async throws -> Void) async throws -> Void,
        withTtsSession: @escaping @Sendable (_ body: @Sendable (TtsSession, SessionState) async throws -> Void) async throws -> Void,
        ttsSupportsPause: @escaping @Sendable () async -> Bool = { false },
        prewarmTtsForAudioInteraction: @escaping @Sendable () async -> Void = {},
        withHistorySession: @escaping @Sendable (_ body: @Sendable (HistorySession) async -> Void) async -> Void,
        historySessionSnapshot: @escaping @Sendable () async -> HistorySession?,
        updateInventory: @escaping @Sendable (_ capability: Capability, _ inventory: [CapabilityInventoryItem]) async -> Void,
        refreshInventory: @escaping @Sendable (_ capability: Capability) async -> Void,
        refreshSttHealth: @escaping @Sendable () async -> Void = {},
        ensurePersistentConnections: @escaping @Sendable () async -> Void
    ) {
        self.current = current
        self.observeStream = observeStream
        self.observeHistory = observeHistory
        self.withLlmSession = withLlmSession
        self.withSttSession = withSttSession
        self.withTtsSession = withTtsSession
        self.ttsSupportsPause = ttsSupportsPause
        self.prewarmTtsForAudioInteraction = prewarmTtsForAudioInteraction
        self.withHistorySession = withHistorySession
        self.historySessionSnapshot = historySessionSnapshot
        self.updateInventory = updateInventory
        self.refreshInventory = refreshInventory
        self.refreshSttHealth = refreshSttHealth
        self.ensurePersistentConnections = ensurePersistentConnections
    }
}

extension CapabilitySessionsClient {
    func withSttSessionValue<T: Sendable>(
        _ body: @escaping @Sendable (SttSession, SessionState) async throws -> T
    ) async throws -> T {
        let valueBox = ValueBox<T>()
        try await withSttSession { session, state in
            let value = try await body(session, state)
            await valueBox.set(value)
        }
        return try await valueBox.requireValue(sessionError: "stt_session_value_missing")
    }

    func observe(_ capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        observeStream(capability, replayCurrent)
    }

    func withTtsSessionValue<T: Sendable>(
        _ body: @escaping @Sendable (TtsSession, SessionState) async throws -> T
    ) async throws -> T {
        let valueBox = ValueBox<T>()
        try await withTtsSession { session, state in
            let value = try await body(session, state)
            await valueBox.set(value)
        }
        return try await valueBox.requireValue(sessionError: "tts_session_value_missing")
    }
}

extension CapabilitySessionsClient {
    static let noop = Self(
        current: { _ in nil },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        observeHistory: { _ in AsyncStream { $0.finish() } },
        withLlmSession: { _ in },
        withSttSession: { _ in },
        withTtsSession: { _ in },
        ttsSupportsPause: { false },
        prewarmTtsForAudioInteraction: {},
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        updateInventory: { _, _ in },
        refreshInventory: { _ in },
        refreshSttHealth: {},
        ensurePersistentConnections: { }
    )

    static let unimplemented = Self(
        current: { capability in
            reportIssue("CapabilitySessionsClient.current(\(capability)) is unimplemented")
            return nil
        },
        observeStream: { capability, _ in
            reportIssue("CapabilitySessionsClient.observe(\(capability)) is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        observeHistory: { _ in
            reportIssue("CapabilitySessionsClient.observeHistory is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        withLlmSession: { _ in
            reportIssue("CapabilitySessionsClient.withLlmSession is unimplemented")
            throw AppError.llmProviderUnavailable(capability: .llm)
        },
        withSttSession: { _ in
            reportIssue("CapabilitySessionsClient.withSttSession is unimplemented")
            throw AppError(
                code: .provider(.unavailable),
                details: AppErrorDetails([
                    "session_error": "provider_unavailable",
                    "capability": Capability.stt.rawValue
                ])
            )
        },
        withTtsSession: { _ in
            reportIssue("CapabilitySessionsClient.withTtsSession is unimplemented")
            throw AppError(
                code: .provider(.unavailable),
                details: AppErrorDetails([
                    "session_error": "provider_unavailable",
                    "capability": Capability.tts.rawValue
                ])
            )
        },
        ttsSupportsPause: {
            reportIssue("CapabilitySessionsClient.ttsSupportsPause is unimplemented")
            return false
        },
        prewarmTtsForAudioInteraction: {
            reportIssue("CapabilitySessionsClient.prewarmTtsForAudioInteraction is unimplemented")
        },
        withHistorySession: { _ in
            reportIssue("CapabilitySessionsClient.withHistorySession is unimplemented")
        },
        historySessionSnapshot: {
            reportIssue("CapabilitySessionsClient.historySessionSnapshot is unimplemented")
            return nil
        },
        updateInventory: { capability, _ in
            reportIssue("CapabilitySessionsClient.updateInventory(\(capability)) is unimplemented")
        },
        refreshInventory: { capability in
            reportIssue("CapabilitySessionsClient.refreshInventory(\(capability)) is unimplemented")
        },
        refreshSttHealth: {
            reportIssue("CapabilitySessionsClient.refreshSttHealth is unimplemented")
        },
        ensurePersistentConnections: {
            reportIssue("CapabilitySessionsClient.ensurePersistentConnections is unimplemented")
        }
    )

    static func live(
        registry: CapabilitySessionRegistry,
        stateRegistry: CapabilitySessionStateRegistry
    ) -> Self {
        Self(
            current: { capability in
                await stateRegistry.currentState(for: capability)
            },
            observeStream: { capability, replay in
                makeStateStream(for: capability, stateRegistry: stateRegistry, replayCurrent: replay)
            },
            observeHistory: { replay in
                makeStateStream(for: .llm, stateRegistry: stateRegistry, replayCurrent: replay)
            },
            withLlmSession: { body in
                try await registry.withLlmSession(body)
            },
            withSttSession: { body in
                try await registry.withSttSession(body)
            },
            withTtsSession: { body in
                try await registry.withTtsSession(body)
            },
            ttsSupportsPause: {
                guard let session = await registry.sessionForTts() else {
                    return false
                }
                return await session.supportsPause()
            },
            prewarmTtsForAudioInteraction: {
                await registry.prewarmTtsForAudioInteraction()
            },
            withHistorySession: { body in
                await registry.withHistorySession(body)
            },
            historySessionSnapshot: {
                await registry.sessionForHistory()
            },
            updateInventory: { capability, inventory in
                await stateRegistry.updateState(for: capability) { state in
                    state.inventory = inventory
                }
            },
            refreshInventory: { capability in
                await registry.refreshInventory(capability: capability)
            },
            refreshSttHealth: {
                await registry.refreshSttHealth()
            },
            ensurePersistentConnections: {
                await registry.ensurePersistentConnections()
            }
        )
    }
}

private enum CapabilitySessionsClientKey: DependencyKey {
    static let liveValue = CapabilitySessionsClient.unimplemented
    static let testValue = CapabilitySessionsClient.unimplemented
    static let previewValue = CapabilitySessionsClient.unimplemented
}

extension DependencyValues {
    var capabilitySessions: CapabilitySessionsClient {
        get { self[CapabilitySessionsClientKey.self] }
        set { self[CapabilitySessionsClientKey.self] = newValue }
    }
}

private extension CapabilitySessionsClient {
    actor ValueBox<T: Sendable> {
        private var value: T?

        func set(_ value: T) {
            self.value = value
        }

        func requireValue(sessionError: String) throws -> T {
            guard let value else {
                throw AppError(
                    code: .provider(.operationFailed),
                    details: AppErrorDetails([
                        "session_error": sessionError
                    ])
                )
            }
            return value
        }
    }

    static func makeStateStream(
        for capability: Capability,
        stateRegistry: CapabilitySessionStateRegistry,
        replayCurrent: Bool
    ) -> AsyncStream<SessionState> {
        AsyncStream { continuation in
            let task = Task {
                let source = await stateRegistry.observe(capability: capability, replayCurrent: replayCurrent)
                for await state in source {
                    continuation.yield(state)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
