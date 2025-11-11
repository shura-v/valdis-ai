import Dependencies
import Foundation
import XCTestDynamicOverlay

struct CapabilitySessionsClient: Sendable {
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>
    var observeHistory: @Sendable (_ replayCurrent: Bool) -> AsyncStream<SessionState>
    var withLlmSession:
        @Sendable (_ connectionId: UUID?, _ body: @Sendable (LlmSession) async -> Void) async -> Void
    var withLlmLease:
        @Sendable (
            _ connectionId: UUID?,
            _ body: @Sendable (SessionLease<LlmSession>) async throws -> Void
        ) async throws -> Void
    var withSttSession:
        @Sendable (_ connectionId: UUID?, _ body: @Sendable (SttSession) async -> Void) async -> Void
    var withTtsSession:
        @Sendable (_ connectionId: UUID?, _ body: @Sendable (TtsSession) async -> Void) async -> Void
    var withHistorySession:
        @Sendable (_ connectionId: UUID?, _ body: @Sendable (HistorySession) async -> Void) async -> Void
    var addBeforeDisconnectHook:
        @Sendable (
            _ capability: Capability,
            _ action: @Sendable @escaping () async -> Void
        ) async -> DisconnectHookToken?
    var removeBeforeDisconnectHook: @Sendable (_ token: DisconnectHookToken) async -> Void
    var updateSelection: @Sendable (CapabilitySessionSelection) async throws -> Void
    var updateSessionForCapability: @Sendable (Capability) async throws -> Void
    var reset: @Sendable (Capability) async -> Void
    var updateInventory: @Sendable (_ capability: Capability, _ inventory: [CapabilityInventoryItem]) async -> Void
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
        withLlmSession: { _, _ in },
        withLlmLease: { _, _ in },
        withSttSession: { _, _ in },
        withTtsSession: { _, _ in },
        withHistorySession: { _, _ in },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
        updateSessionForCapability: { _ in },
        reset: { _ in },
        updateInventory: { _, _ in }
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
        withLlmSession: { _, _ in
            XCTFail("CapabilitySessionsClient.withLlmSession is unimplemented")
        },
        withLlmLease: { _, _ in
            XCTFail("CapabilitySessionsClient.withLlmLease is unimplemented")
        },
        withSttSession: { _, _ in
            XCTFail("CapabilitySessionsClient.withSttSession is unimplemented")
        },
        withTtsSession: { _, _ in
            XCTFail("CapabilitySessionsClient.withTtsSession is unimplemented")
        },
        withHistorySession: { _, _ in
            XCTFail("CapabilitySessionsClient.withHistorySession is unimplemented")
        },
        addBeforeDisconnectHook: { capability, _ in
            XCTFail("CapabilitySessionsClient.addBeforeDisconnectHook(\(capability)) is unimplemented")
            return nil
        },
        removeBeforeDisconnectHook: { _ in
            XCTFail("CapabilitySessionsClient.removeBeforeDisconnectHook is unimplemented")
        },
        updateSelection: { _ in
            XCTFail("CapabilitySessionsClient.updateSelection is unimplemented")
        },
        updateSessionForCapability: { capability in
            XCTFail("CapabilitySessionsClient.updateSessionForCapability(\(capability)) is unimplemented")
        },
        reset: { capability in
            XCTFail("CapabilitySessionsClient.reset(\(capability)) is unimplemented")
        },
        updateInventory: { capability, _ in
            XCTFail("CapabilitySessionsClient.updateInventory(\(capability)) is unimplemented")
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
            withLlmSession: { connectionId, body in
                let contextualConnectionId = connectionIdFromContext(for: .llm)
                await registry.withLlmSession(
                    connectionId: connectionId ?? contextualConnectionId,
                    body
                )
            },
            withLlmLease: { connectionId, body in
                let contextualConnectionId = connectionIdFromContext(for: .llm)
                try await registry.withLlmLease(
                    connectionId: connectionId ?? contextualConnectionId,
                    body
                )
            },
            withSttSession: { connectionId, body in
                let contextualConnectionId = connectionIdFromContext(for: .stt)
                await registry.withSttSession(
                    connectionId: connectionId ?? contextualConnectionId,
                    body
                )
            },
            withTtsSession: { connectionId, body in
                let contextualConnectionId = connectionIdFromContext(for: .tts)
                await registry.withTtsSession(
                    connectionId: connectionId ?? contextualConnectionId,
                    body
                )
            },
            withHistorySession: { connectionId, body in
                let contextualConnectionId = connectionIdFromContext(for: .llm)
                await registry.withHistorySession(
                    connectionId: connectionId ?? contextualConnectionId,
                    body
                )
            },
            addBeforeDisconnectHook: { capability, action in
                await stateRegistry.addBeforeDisconnectHook(capability: capability, action: action)
            },
            removeBeforeDisconnectHook: { token in
                await stateRegistry.removeBeforeDisconnectHook(token)
            },
            updateSelection: { selection in
                try await registry.updateSelection(selection)
            },
            updateSessionForCapability: { capability in
                try await registry.updateSession(capability: capability)
            },
            reset: { capability in
                await registry.reset(capability: capability)
            },
            updateInventory: { capability, inventory in
                await stateRegistry.updateState(for: capability) { state in
                    state.inventory = inventory
                }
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
    static func connectionIdFromContext(for capability: Capability) -> UUID? {
        guard let context = CapabilitySessionDisconnectContext.current else { return nil }
        guard context.token.capability == capability else { return nil }
        return context.token.connectionId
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
