import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureFlushTests: XCTestCase {
    func testLocalFlushUsesTempHistoryAndPromptMode() async {
        let conversationID = UUID()
        let messageID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Local",
            baseURL: "http://localhost"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "llama3",
            params: nil,
            updatedAt: timestamp
        )
        let pendingMessages = LockIsolated(
            [
                TempMessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    role: .user,
                    text: "Hello",
                    createdAt: timestamp,
                    updatedAt: timestamp
                )
            ]
        )

        let storageClient = makeStorageClient(pending: pendingMessages)

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )

        let ingests = LockIsolated<[LocalMessageRequest]>([])
        let starts = LockIsolated<[LocalMessageRequest]>([])
        let localFacet = LocalMessageFacetClient(
            ingest: { request in
                ingests.withValue { $0.append(request) }
            },
            startResponse: { request in
                starts.withValue { $0.append(request) }
            },
            submit: { _ in }
        )

        var messagesClient = MessagesClient.testValue
        messagesClient.orderedMessages = { _ in [] }

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                promptMode: .voice,
                isSessionConnected: true,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = localFacet
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
            $0.storageClient = storageClient
        }

        await store.send(ChatConversationFeature.Action.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(
            ChatConversationFeature.Action._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hello", id: messageID)]
            )
        )

        await store.receive(
            ChatConversationFeature.Action._localSubmissionFinished(
                conversationID,
                [messageID]
            )
        ) {
            $0.isFlushInFlight = false
            $0.presentedError = nil
        }

        XCTAssertEqual(ingests.value.count, 1)
        XCTAssertEqual(starts.value.count, 1)
        XCTAssertEqual(ingests.value.first?.promptMode, .voice)
        XCTAssertEqual(starts.value.first?.promptMode, .voice)
    }

    func testServerFlushDefersWhenNotConnected() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "gpt",
            params: nil,
            updatedAt: Date()
        )
        let pendingMessages = LockIsolated(
            [
                TempMessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ]
        )

        let storageClient = makeStorageClient(pending: pendingMessages)

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )

        var messagesClient = MessagesClient.testValue
        messagesClient.orderedMessages = { _ in [] }

        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in
                XCTFail("submit should not be called when connection is unavailable")
                return ServerBackedMessageSubmitResult(messageIDs: [])
            },
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSessionConnected: false,
                historyPhase: .idle
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = facetClient
            $0.messages = messagesClient
            $0.conversations = .testValue
            $0.storageClient = storageClient
        }

        await store.send(ChatConversationFeature.Action.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(
            ChatConversationFeature.Action._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hi", id: messageID)]
            )
        )

        await store.receive(ChatConversationFeature.Action._flushDeferred(conversationID)) {
            $0.isFlushInFlight = false
            $0.presentedError = nil
        }
    }

    func testServerFlushUsesSessionStateConnection() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "gpt",
            params: nil,
            updatedAt: Date()
        )
        let pendingMessages = LockIsolated(
            [
                TempMessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ]
        )

        let storageClient = makeStorageClient(pending: pendingMessages)

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )

        var messagesClient = MessagesClient.testValue
        messagesClient.orderedMessages = { _ in [] }

        let submissions = LockIsolated<[ServerBackedMessageSubmitRequest]>([])
        var serverFacet = ServerBackedMessageFacetClient.testValue
        serverFacet.submit = { request in
            submissions.withValue { $0.append(request) }
            return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
        }

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSessionConnected: false,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = .testValue
            $0.storageClient = storageClient
        }

        await store.send(ChatConversationFeature.Action.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(
            ChatConversationFeature.Action._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hi", id: messageID)]
            )
        )

        await store.receive(
            ChatConversationFeature.Action._serverSubmissionFinished(
                conversationID,
                [messageID]
            )
        ) {
            $0.isFlushInFlight = false
            $0.presentedError = nil
        }

        XCTAssertEqual(submissions.value.count, 1)
        XCTAssertEqual(submissions.value.first?.items.map(\.id), [messageID])
    }

    func testFlushResolvesWhenMessagesAlreadyPersisted() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "gpt",
            params: nil,
            updatedAt: Date()
        )
        let pendingMessages = LockIsolated(
            [
                TempMessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ]
        )
        let storageClient = makeStorageClient(pending: pendingMessages)

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )

        let storedSnapshot = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .user,
            text: "Hi",
            createdAt: Date(),
            updatedAt: Date()
        )

        var messagesClient = MessagesClient.testValue
        messagesClient.orderedMessages = { _ in [storedSnapshot] }

        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in
                XCTFail("submit should not be called when messages already exist")
                return ServerBackedMessageSubmitResult(messageIDs: [])
            },
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSessionConnected: true,
                historyPhase: .idle
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = facetClient
            $0.localMessageFacet = .testValue
            $0.messages = messagesClient
            $0.conversations = .testValue
            $0.chatSettings = .testValue
            $0.storageClient = storageClient
        }

        await store.send(ChatConversationFeature.Action.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(
            ChatConversationFeature.Action._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hi", id: messageID)]
            )
        )

        await store.receive(ChatConversationFeature.Action._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
            $0.presentedError = nil
        }
    }

    func testHistorySyncSuccessTriggersFlushFromTempHistory() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "gpt",
            params: nil,
            updatedAt: Date()
        )
        let pendingMessages = LockIsolated(
            [
                TempMessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    role: .user,
                    text: "Hi",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ]
        )
        let storageClient = makeStorageClient(pending: pendingMessages)

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )

        var messagesClient = MessagesClient.testValue
        messagesClient.orderedMessages = { _ in [] }

        let submissions = LockIsolated<[ServerBackedMessageSubmitRequest]>([])
        var serverFacet = ServerBackedMessageFacetClient.testValue
        serverFacet.submit = { request in
            submissions.withValue { $0.append(request) }
            return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
        }

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        var conversationsClient = ConversationsClient.testValue
        conversationsClient.snapshot = { _ in nil }

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSessionConnected: true,
                hasRequestedPrimarySync: true,
                historyPhase: .syncing,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.chatSettings = .testValue
            $0.storageClient = storageClient
        }

        await store.send(
            ChatConversationFeature.Action._historySyncFinished(conversationID, .success)
        ) {
            $0.historyPhase = .idle
            $0.isSending = false
            $0.lastSentMessageId = nil
            $0.isHistoryTransportBlocked = false
            $0.isHistoryManualRetryInFlight = false
            $0.presentedError = nil
            $0.isFlushInFlight = true
        }

        await store.receive(
            ChatConversationFeature.Action._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hi", id: messageID)]
            )
        )

        await store.receive(
            ChatConversationFeature.Action._serverSubmissionFinished(
                conversationID,
                [messageID]
            )
        ) {
            $0.isFlushInFlight = false
            $0.presentedError = nil
        }

        XCTAssertEqual(submissions.value.count, 1)
        XCTAssertEqual(submissions.value.first?.items.map(\.id), [messageID])
    }
}

// MARK: - Helpers

private func makeStorageClient(
    pending: LockIsolated<[TempMessageSnapshot]>
) -> StorageClient {
    let tempHistory = StorageTempHistoryClient(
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
        hasPendingMessages: { conversationId in
            pending.withValue { snapshots in
                snapshots.contains { $0.conversationId == conversationId }
            }
        },
        pendingMessages: { conversationId in
            pending.withValue { snapshots in
                snapshots.filter { $0.conversationId == conversationId }
            }
        },
        markMessagesAcknowledged: { ids in
            pending.withValue { snapshots in
                snapshots.removeAll { ids.contains($0.id) }
            }
        },
        deleteConversation: { conversationId in
            pending.withValue { snapshots in
                snapshots.removeAll { $0.conversationId == conversationId }
            }
        },
        deleteMessage: { messageId in
            pending.withValue { snapshots in
                snapshots.removeAll { $0.id == messageId }
            }
        }
    )

    return StorageClient(
        selections: .unimplemented,
        providerInstances: .unimplemented,
        installables: .unimplemented,
        conversations: .unimplemented,
        tempHistory: tempHistory,
        lastResource: .unimplemented
    )
}
