import Dependencies
import Foundation
import XCTestDynamicOverlay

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
    var withHistorySession: @Sendable (_ body: @Sendable (HistorySession) async -> Void) async -> Void
    var historySessionSnapshot: @Sendable () async -> HistorySession?
    var updateInventory: @Sendable (_ capability: Capability, _ inventory: [CapabilityInventoryItem]) async -> Void
    var refreshInventory: @Sendable (_ capability: Capability) async -> Void
    var ensurePersistentConnections: @Sendable () async -> Void
}

extension CapabilitySessionsClient {
    func observe(_ capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        observeStream(capability, replayCurrent)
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
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        updateInventory: { _, _ in },
        refreshInventory: { _ in },
        ensurePersistentConnections: { }
    )

    static let unimplemented = Self(
        current: { capability in
            XCTFail("CapabilitySessionsClient.current(\(capability)) is unimplemented")
            return nil
        },
        observeStream: { capability, _ in
            XCTFail("CapabilitySessionsClient.observe(\(capability)) is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        observeHistory: { _ in
            XCTFail("CapabilitySessionsClient.observeHistory is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        withLlmSession: { _ in
            XCTFail("CapabilitySessionsClient.withLlmSession is unimplemented")
            throw AppError.llmProviderUnavailable(capability: .llm)
        },
        withSttSession: { _ in
            XCTFail("CapabilitySessionsClient.withSttSession is unimplemented")
            throw AppError(
                code: .provider(.unavailable),
                details: AppErrorDetails([
                    "session_error": "provider_unavailable",
                    "capability": Capability.stt.rawValue
                ])
            )
        },
        withTtsSession: { _ in
            XCTFail("CapabilitySessionsClient.withTtsSession is unimplemented")
            throw AppError(
                code: .provider(.unavailable),
                details: AppErrorDetails([
                    "session_error": "provider_unavailable",
                    "capability": Capability.tts.rawValue
                ])
            )
        },
        withHistorySession: { _ in
            XCTFail("CapabilitySessionsClient.withHistorySession is unimplemented")
        },
        historySessionSnapshot: {
            XCTFail("CapabilitySessionsClient.historySessionSnapshot is unimplemented")
            return nil
        },
        updateInventory: { capability, _ in
            XCTFail("CapabilitySessionsClient.updateInventory(\(capability)) is unimplemented")
        },
        refreshInventory: { capability in
            XCTFail("CapabilitySessionsClient.refreshInventory(\(capability)) is unimplemented")
        },
        ensurePersistentConnections: {
            XCTFail("CapabilitySessionsClient.ensurePersistentConnections is unimplemented")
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
