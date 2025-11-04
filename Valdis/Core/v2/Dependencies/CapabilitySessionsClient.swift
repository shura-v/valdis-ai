import Dependencies
import Foundation
import XCTestDynamicOverlay

struct CapabilitySessionsClient: Sendable {
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) -> AsyncStream<SessionState>
    var withLlmSession: @Sendable (_ body: @Sendable (LlmSession) async -> Void) async -> Void
    var withSttSession: @Sendable (_ body: @Sendable (SttSession) async -> Void) async -> Void
    var withTtsSession: @Sendable (_ body: @Sendable (TtsSession) async -> Void) async -> Void
    var withHistorySession: @Sendable (_ body: @Sendable (HistorySession) async -> Void) async -> Void
    var addBeforeDisconnectHook:
        @Sendable (
            _ capability: Capability,
            _ action: @Sendable @escaping () async -> Void
        ) async -> DisconnectHookToken?
    var removeBeforeDisconnectHook: @Sendable (_ token: DisconnectHookToken) async -> Void
}

extension CapabilitySessionsClient {
    func observe(_ capability: Capability, replayCurrent: Bool = true) -> AsyncStream<SessionState> {
        observeStream(capability, replayCurrent)
    }
}

extension CapabilitySessionsClient {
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
        withLlmSession: { _ in
            XCTFail("CapabilitySessionsClient.withLlmSession is unimplemented")
        },
        withSttSession: { _ in
            XCTFail("CapabilitySessionsClient.withSttSession is unimplemented")
        },
        withTtsSession: { _ in
            XCTFail("CapabilitySessionsClient.withTtsSession is unimplemented")
        },
        withHistorySession: { _ in
            XCTFail("CapabilitySessionsClient.withHistorySession is unimplemented")
        },
        addBeforeDisconnectHook: { capability, _ in
            XCTFail("CapabilitySessionsClient.addBeforeDisconnectHook(\(capability)) is unimplemented")
            return nil
        },
        removeBeforeDisconnectHook: { _ in
            XCTFail("CapabilitySessionsClient.removeBeforeDisconnectHook is unimplemented")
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
            withLlmSession: { body in
                let connectionId = connectionIdFromContext(for: .llm)
                await registry.withLlmSession(connectionId: connectionId, body)
            },
            withSttSession: { body in
                let connectionId = connectionIdFromContext(for: .stt)
                await registry.withSttSession(connectionId: connectionId, body)
            },
            withTtsSession: { body in
                let connectionId = connectionIdFromContext(for: .tts)
                await registry.withTtsSession(connectionId: connectionId, body)
            },
            withHistorySession: { body in
                let connectionId = connectionIdFromContext(for: .history)
                await registry.withHistorySession(connectionId: connectionId, body)
            },
            addBeforeDisconnectHook: { capability, action in
                await stateRegistry.addBeforeDisconnectHook(capability: capability, action: action)
            },
            removeBeforeDisconnectHook: { token in
                await stateRegistry.removeBeforeDisconnectHook(token)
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
