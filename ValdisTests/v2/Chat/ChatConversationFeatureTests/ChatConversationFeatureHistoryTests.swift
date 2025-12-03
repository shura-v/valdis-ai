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
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.presentedError = nil
            state.historyPhase = .idle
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
        }

        let error = HistorySyncError(message: "history sync failed")

        await store.send(._historySyncFinished(conversationID, .failed(error))) { state in
            state.presentedError = "history sync failed"
            state.historyPhase = .failed("history sync failed")
        }

        await store.finish()
    }

    func testHistoryManualRetryStartsSyncWhenBlocked() async {
        let conversationID = UUID()
        let retryInvocations = LockIsolated(0)

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                historyPhase: .idle,
                isHistoryTransportBlocked: true
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = HistoryClient(
                syncConversation: { _ in .skipped },
                state: { _ in .initial },
                retryBlockedConversation: { _ in
                    retryInvocations.withValue { $0 += 1 }
                    return .success
                }
            )
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(.retryHistorySync) {
            $0.isHistoryManualRetryInFlight = true
            $0.historyPhase = .syncing
            $0.presentedError = nil
        }

        await store.receive(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isSending = false
            state.lastSentMessageId = nil
            state.isHistoryTransportBlocked = false
            state.isHistoryManualRetryInFlight = false
            state.presentedError = nil
        }

        XCTAssertEqual(retryInvocations.value, 1)
        await store.finish()
    }

    func testHistoryManualRetryStartsSyncWhenFailed() async {
        let conversationID = UUID()
        let retryInvocations = LockIsolated(0)

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                historyPhase: .failed("Connection unavailable"),
                isHistoryTransportBlocked: true
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = HistoryClient(
                syncConversation: { _ in .skipped },
                state: { _ in .initial },
                retryBlockedConversation: { _ in
                    retryInvocations.withValue { $0 += 1 }
                    return .success
                }
            )
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(.retryHistorySync) {
            $0.isHistoryManualRetryInFlight = true
            $0.historyPhase = .syncing
            $0.presentedError = nil
        }

        await store.receive(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isSending = false
            state.lastSentMessageId = nil
            state.isHistoryTransportBlocked = false
            state.isHistoryManualRetryInFlight = false
            state.presentedError = nil
        }

        XCTAssertEqual(retryInvocations.value, 1)
        await store.finish()
    }

    func testHistoryManualRetryFailureShowsGuidance() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                historyPhase: .idle,
                isHistoryTransportBlocked: true,
                isHistoryManualRetryInFlight: true
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        let error = HistorySyncError(
            message: "Connection unavailable",
            details: ["reason": "connection_unavailable"]
        )

        await store.send(._historySyncFinished(conversationID, .failed(error))) { state in
            state.historyPhase = .failed("Connection unavailable")
            state.isHistoryManualRetryInFlight = false
            state.isHistoryTransportBlocked = true
            state.presentedError = historyTransportRetryGuidance
            state.isFlushInFlight = false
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
