import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureGeneralTests: XCTestCase {
    func testIsSendingClearsAfterConversationItemAdded() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: nil, provider: provider)
            }
        )
        let uuidValues = LockIsolated([messageID, UUID()])
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = DateGenerator { fixedDate }
        }

        await store.send(.sendText("Hello")) {
            $0.sendValidationState = .validating
        }

        await store.receive(._sendTextValidated("Hello")) {
            $0.isSending = true
            $0.lastSentMessageId = messageID
            $0.sendValidationState = .accepted
        }

        let event = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: messageID,
            seq: 1,
            role: .user,
            text: "Hello",
            createdAt: fixedDate,
            updatedAt: fixedDate,
            isDeleted: false
        )

        await store.send(.sessionEvent(.conversationItemAdded(event))) {
            $0.isSending = false
            $0.lastSentMessageId = nil
            $0.sendValidationState = .accepted
        }

        await store.finish()
    }

    func testSessionConnectivityChangedEmitsConnectedEvent() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                connectionState: .connecting,
                historyPhase: .idle
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = HistoryClient(
                syncConversation: { _ in .success },
                state: { _ in .initial }
            )
            $0.chatSelection = .testValue
            $0.chatSettings = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
            $0.storageClient = makeEmptyStorageClient()
        }

        await store.send(.sessionConnectivityChanged(sessionState)) {
            $0.sessionState = sessionState
            $0.isSessionConnected = true
        }

        await store.receive(.sessionEvent(.connected)) {
            $0.isSessionConnected = true
            $0.connectionState = .connected
            $0.presentedError = nil
            $0.historyPhase = .syncing
            $0.hasRequestedPrimarySync = true
        }

        await store.receive(.delegate(.requestPrimarySync))

        await store.receive(._historySyncFinished(conversationID, .success)) {
            $0.historyPhase = .idle
            $0.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }
    }

    func testSessionConnectivityChangedEmitsDisconnectedEvent() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connecting,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                isSessionConnected: true,
                hasRequestedPrimarySync: true,
                connectionState: .connected
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSelection = .testValue
            $0.chatSettings = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
        }

        await store.send(.sessionConnectivityChanged(sessionState)) {
            $0.sessionState = sessionState
            $0.isSessionConnected = false
        }

        await store.receive(
            .sessionEvent(
                .disconnected(
                    RealtimeSessionDisconnection(reason: nil, willRetry: true)
                )
            )
        ) {
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.connectionState = .connecting
            $0.isFlushInFlight = false
            $0.presentedError = nil
        }
    }

    func testConnectedEventClearsLoadingAndRequestsSync() async {
        let conversationID = UUID()

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                isSessionConnected: false,
                hasRequestedPrimarySync: false,
                isFlushInFlight: false
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.conversations = .testValue
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.presentedError = nil
            state.hasRequestedPrimarySync = true
            state.connectionState = .connected
            state.historyPhase = .syncing
        }

        await store.receive(.delegate(.requestPrimarySync))
        await store.receive(._historySyncFinished(conversationID, .skipped)) { state in
            state.historyPhase = .idle
        }

        await store.finish()
    }
}

private func makeEmptyStorageClient() -> StorageClient {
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
