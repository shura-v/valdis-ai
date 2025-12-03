import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureHistoryTests: XCTestCase {
    func testHistoryHydrationTransitionsToIdle() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.presentedError = nil
            state.historyPhase = .idle
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) { state in
            state.isFlushInFlight = false
        }

        await store.finish()
    }

    func testHistoryFailureSetsError() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.storageClient = emptyStorageClient()
        }

        let error = HistorySyncError(message: "history sync failed")

        await store.send(._historySyncFinished(conversationID, .failed(error))) { state in
            state.presentedError = "history sync failed"
            state.historyPhase = .failed("history sync failed")
        }

        await store.finish()
    }

    func testSessionConnectedDoesNotTriggerDuplicateHistorySync() async {
        let conversationID = UUID()
        let historySyncCount = LockIsolated(0)

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                isSessionConnected: false,
                hasRequestedPrimarySync: true,
                connectionState: .connecting,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
            $0.history = HistoryClient(
                syncConversation: { _ in
                    historySyncCount.withValue { $0 += 1 }
                    return .success
                },
                state: { _ in .initial },
                retryBlockedConversation: { _ in .success }
            )
            $0.storageClient = emptyStorageClient()
        }

        await store.send(.sessionEvent(.connected)) {
            $0.isSessionConnected = true
            $0.connectionState = .connected
            $0.presentedError = nil
        }

        XCTAssertEqual(historySyncCount.value, 0)
        await store.finish()
    }
}

private func emptyStorageClient() -> StorageClient {
    StorageClient(
        selections: .unimplemented,
        providerInstances: .unimplemented,
        installables: .unimplemented,
        conversations: .unimplemented,
        tempHistory: StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { _ in },
            promoteConversation: { _, _ in },
            promoteMessage: { _, _ in
                MessagePromotionResult(
                    promotedMessageIDs: [],
                    cursor: MessagePromotionCursor(),
                    didAdvanceCursor: false
                )
            },
            hasPendingMessages: { _ in false },
            pendingMessages: { _ in [] },
            markMessagesAcknowledged: { _ in },
            deleteConversation: { _ in },
            deleteMessage: { _ in }
        ),
        lastResource: .unimplemented
    )
}
