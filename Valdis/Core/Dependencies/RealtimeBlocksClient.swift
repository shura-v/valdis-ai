import Dependencies
import Foundation
import XCTestDynamicOverlay

struct RealtimeBlocksClient: Sendable {
    var recordDisconnectAfterSend: @Sendable (_ kind: RealtimeBlockKind, _ snapshot: ProviderSnapshot, _ conversationID: UUID?) async -> Void
    var isBlocked: @Sendable (_ kind: RealtimeBlockKind, _ conversationID: UUID?) async -> Bool
    var updateSnapshot: @Sendable (_ snapshot: ProviderSnapshot?) async -> Void
    var isBlockedHistory: @Sendable (_ conversationID: UUID) async -> Bool
    var isBlockedConversationList: @Sendable () async -> Bool
    var isBlockedMessageCreation: @Sendable (_ conversationID: UUID) async -> Bool
}

extension RealtimeBlocksClient {
    static let unimplemented = Self(
        recordDisconnectAfterSend: { _, _, _ in
            XCTFail("RealtimeBlocksClient.recordDisconnectAfterSend is unimplemented")
        },
        isBlocked: { _, _ in
            XCTFail("RealtimeBlocksClient.isBlocked is unimplemented")
            return false
        },
        updateSnapshot: { _ in
            XCTFail("RealtimeBlocksClient.updateSnapshot is unimplemented")
        },
        isBlockedHistory: { _ in
            XCTFail("RealtimeBlocksClient.isBlockedHistory is unimplemented")
            return false
        },
        isBlockedConversationList: {
            XCTFail("RealtimeBlocksClient.isBlockedConversationList is unimplemented")
            return false
        },
        isBlockedMessageCreation: { _ in
            XCTFail("RealtimeBlocksClient.isBlockedMessageCreation is unimplemented")
            return false
        }
    )

    static let testValue = Self(
        recordDisconnectAfterSend: { _, _, _ in },
        isBlocked: { _, _ in false },
        updateSnapshot: { _ in },
        isBlockedHistory: { _ in false },
        isBlockedConversationList: { false },
        isBlockedMessageCreation: { _ in false }
    )

    static let noop = testValue

    static func live(registry: RealtimeBlocksRegistry) -> Self {
        Self(
            recordDisconnectAfterSend: { kind, snapshot, conversationID in
                await registry.recordDisconnectAfterSend(kind: kind, snapshot: snapshot, conversationID: conversationID)
            },
            isBlocked: { kind, conversationID in
                await registry.isBlocked(kind: kind, conversationID: conversationID)
            },
            updateSnapshot: { snapshot in
                await registry.updateSnapshot(snapshot)
            },
            isBlockedHistory: { conversationID in
                await registry.isBlocked(kind: .historySync, conversationID: conversationID)
            },
            isBlockedConversationList: {
                await registry.isBlocked(kind: .conversationList, conversationID: nil)
            },
            isBlockedMessageCreation: { conversationID in
                await registry.isBlocked(kind: .messageCreate, conversationID: conversationID)
            }
        )
    }
}

private enum RealtimeBlocksClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = RealtimeBlocksClient.unimplemented
    static let testValue = RealtimeBlocksClient.testValue
    static let previewValue = RealtimeBlocksClient.testValue
}

extension DependencyValues {
    var realtimeBlocks: RealtimeBlocksClient {
        get { self[RealtimeBlocksClientKey.self] }
        set { self[RealtimeBlocksClientKey.self] = newValue }
    }
}
