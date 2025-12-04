import Dependencies
import Foundation
import XCTestDynamicOverlay

struct RealtimeBlocksClient: Sendable {
    var recordDisconnectAfterSend: @Sendable (
        _ kind: RealtimeBlockKind,
        _ snapshot: ProviderSnapshot,
        _ conversationID: UUID?,
        _ context: RealtimeBlockContext
    ) async -> Void
    var isBlocked: @Sendable (_ kind: RealtimeBlockKind, _ conversationID: UUID?) async -> Bool
    var updateSnapshot: @Sendable (_ snapshot: ProviderSnapshot?) async -> Void
    var isBlockedHistory: @Sendable (_ conversationID: UUID) async -> Bool
    var isBlockedConversationList: @Sendable () async -> Bool
    var isBlockedMessageCreation: @Sendable (_ conversationID: UUID) async -> Bool
    var takeLastBlock: @Sendable () async -> RealtimeBlock?
}

extension RealtimeBlocksClient {
    static let unimplemented = Self(
        recordDisconnectAfterSend: { _, _, _, _ in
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
        },
        takeLastBlock: {
            XCTFail("RealtimeBlocksClient.takeLastBlock is unimplemented")
            return nil
        }
    )

    static let testValue = Self(
        recordDisconnectAfterSend: { _, _, _, _ in },
        isBlocked: { _, _ in false },
        updateSnapshot: { _ in },
        isBlockedHistory: { _ in false },
        isBlockedConversationList: { false },
        isBlockedMessageCreation: { _ in false },
        takeLastBlock: { nil }
    )

    static let noop = testValue

    static func live(registry: RealtimeBlocksRegistry) -> Self {
        Self(
            recordDisconnectAfterSend: { kind, snapshot, conversationID, context in
                await registry.recordDisconnectAfterSend(
                    kind: kind,
                    snapshot: snapshot,
                    conversationID: conversationID,
                    context: context
                )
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
            },
            takeLastBlock: {
                await registry.takeLastBlock()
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
