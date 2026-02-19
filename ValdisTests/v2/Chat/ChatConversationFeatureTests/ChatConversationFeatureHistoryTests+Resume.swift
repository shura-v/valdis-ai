import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
extension ChatConversationFeatureHistoryTests {
    func testRetryActiveInferenceStartsLocalResponse() async {
        let conversationID = UUID()
        let userMessageID = UUID()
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
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )
        let startRequests = LockIsolated<[LocalMessageRequest]>([])
        let uuidValues = LockIsolated([UUID(), UUID()])
        let timestamp = Date()
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: []
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _ , _, _ in
                [
                    MessageSnapshot(
                        id: userMessageID,
                        conversationId: conversationID,
                        seq: 1,
                        isDeleted: false,
                        role: .user,
                        text: "Hello",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                ]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                presentedError: "Failure",
                activeConversationId: conversationID,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
            $0.storageClient = emptyStorageClient()
            $0.localMessageFacet = LocalMessageFacetClient(
                ingest: { _ in },
                startResponse: { request in
                    startRequests.withValue { $0.append(request) }
                },
                submit: { _ in },
                edit: { _ in },
                cancelActiveInference: { _ in },
                regenerateTitle: { _, _ in .started }
            )
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.retryActiveInference) {
            $0.presentedError = nil
        }

        await store.receive(._retryActiveInferenceNoPending)

        await store.finish()

        let capturedRequests = startRequests.withValue { value -> [LocalMessageRequest] in
            let snapshot = value
            return snapshot
        }
        XCTAssertEqual(capturedRequests.count, 1)
        XCTAssertEqual(capturedRequests.first?.conversationID, conversationID)
        XCTAssertEqual(capturedRequests.first?.replyTo, userMessageID)
        XCTAssertEqual(capturedRequests.first?.items.count, 0)
        XCTAssertEqual(capturedRequests.first?.model, "llama3")
    }

    func testRetryActiveInferenceIgnoresTempHistoryForLocalProvider() async {
        let conversationID = UUID()
        let userMessageID = UUID()
        let pendingID = UUID()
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
            updatedAt: Date()
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )
        let startRequests = LockIsolated<[LocalMessageRequest]>([])
        let timestamp = Date()
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: []
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _ , _, _ in
                [
                    MessageSnapshot(
                        id: userMessageID,
                        conversationId: conversationID,
                        seq: 1,
                        isDeleted: false,
                        role: .user,
                        text: "Hello",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                ]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let tempHistory = StorageTempHistoryClient(
            createMessage: { _ in },
            promoteMessage: { _, _ in
                MessagePromotionResult(
                    promotedMessageIDs: [],
                    cursor: MessagePromotionCursor(),
                    didAdvanceCursor: false
                )
            },
            hasPendingMessages: { _ in true },
            pendingMessages: { conversationId in
                XCTAssertEqual(conversationId, conversationID)
                return [
                    TempMessageSnapshot(
                        id: pendingID,
                        conversationId: conversationID,
                        role: .user,
                        text: "Pending temp",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                ]
            },
            markMessagesAcknowledged: { _ in },
            deleteMessage: { _ in },
        )

        let storageClient = StorageClient(
            selections: .unimplemented,
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: tempHistory,
            lastResource: .unimplemented
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                presentedError: "Failure",
                activeConversationId: conversationID,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
            $0.storageClient = storageClient
            $0.localMessageFacet = LocalMessageFacetClient(
                ingest: { _ in },
                startResponse: { request in
                    startRequests.withValue { $0.append(request) }
                },
                submit: { _ in },
                edit: { _ in },
                cancelActiveInference: { _ in },
                regenerateTitle: { _, _ in .started }
            )
        }

        await store.send(.retryActiveInference) {
            $0.presentedError = nil
        }

        await store.receive(._retryActiveInferenceNoPending)

        await store.finish()

        let capturedRequests = startRequests.withValue { value -> [LocalMessageRequest] in
            value
        }
        XCTAssertEqual(capturedRequests.count, 1)
        XCTAssertEqual(capturedRequests.first?.conversationID, conversationID)
        XCTAssertEqual(capturedRequests.first?.replyTo, userMessageID)
        XCTAssertEqual(capturedRequests.first?.items.count, 0)
        XCTAssertEqual(capturedRequests.first?.model, "llama3")
    }

    func testRetryActiveInferenceFlushesTempHistory() async {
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
            resourceID: "gpt-4",
            params: nil,
            updatedAt: Date()
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: selection, provider: provider) }
        )

        let pendingMessages = LockIsolated(
            [
                TempMessageSnapshot(
                    id: messageID,
                    conversationId: conversationID,
                    role: .user,
                    text: "Hello pending",
                    createdAt: Date(),
                    updatedAt: Date()
                )
            ]
        )

        let tempHistory = StorageTempHistoryClient(
            createMessage: { _ in },
            promoteMessage: { temp, durable in
                pendingMessages.withValue { snapshots in
                    snapshots.removeAll { $0.id == temp.id }
                }
                return MessagePromotionResult(
                    promotedMessageIDs: [durable.id],
                    cursor: MessagePromotionCursor(lastSyncTimestamp: durable.updatedAt, lastMessageID: durable.id),
                    didAdvanceCursor: true
                )
            },
            hasPendingMessages: { conversationId in
                pendingMessages.withValue { snapshots in
                    snapshots.contains { $0.conversationId == conversationId }
                }
            },
            pendingMessages: { conversationId in
                pendingMessages.withValue { snapshots in
                    snapshots.filter { $0.conversationId == conversationId }
                }
            },
            markMessagesAcknowledged: { _ in },
            deleteMessage: { _ in },
        )

        let storageClient = StorageClient(
            selections: .unimplemented,
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: tempHistory,
            lastResource: .unimplemented
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _ , _, _ in [] },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let submissions = LockIsolated<[ServerBackedMessageSubmitRequest]>([])
        var serverFacet = ServerBackedMessageFacetClient.testValue
        serverFacet.submit = { request in
            submissions.withValue { $0.append(request) }
            return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
        }

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSessionConnected: true,
                historyPhase: .idle
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.storageClient = storageClient
            $0.messages = messagesClient
        }

        store.exhaustivity = .off

        await store.send(.retryActiveInference) {
            $0.presentedError = nil
        }

        await store.receive(.flushBufferedMessages) {
            $0.isFlushInFlight = true
        }

        await store.receive(
            ChatConversationFeature.Action._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hello pending", id: messageID)]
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

    func testHistorySyncStartsResponseWhenLastMessageIsUser() async throws {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let now = Date()
        let userTrailing = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: "Pending question",
            createdAt: now,
            updatedAt: now
        )

        let assistantMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .assistant,
            text: "Previous answer",
            createdAt: now.addingTimeInterval(-10),
            updatedAt: now.addingTimeInterval(-10)
        )

        let initialUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: "Hello",
            createdAt: now.addingTimeInterval(-20),
            updatedAt: now.addingTimeInterval(-20)
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { id , _, _ in
                XCTAssertEqual(id, conversationID)
                return [initialUser, assistantMessage, userTrailing]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let conversationsClient = ConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _ in },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { id in
                XCTAssertEqual(id, conversationID)
                return ConversationSnapshot(
                    id: conversationID,
                    title: nil,
                    createdAt: now,
                    lastActivityAt: now,
                    state: .idle
                )
            },
            listOrderedByActivity: { [] }
        )

        let selectionSnapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model-x",
            params: nil,
            updatedAt: now
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selectionSnapshot },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selectionSnapshot, provider: provider)
            }
        )

        let resumeExpectation = expectation(description: "resume called")
        let resumeRecorder = ResumeRecorder()

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                XCTFail("submit should not be invoked during history resume")
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            edit: { _ in },
            resumeResponse: { request in
                await resumeRecorder.record(request)
                resumeExpectation.fulfill()
            },
            cancelActiveInference: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil,
            inventory: []
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                isSessionConnected: true,
                historyPhase: .syncing,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }

        await fulfillment(of: [resumeExpectation], timeout: 1.0)

        let capturedRequests = await resumeRecorder.all()
        XCTAssertEqual(capturedRequests.count, 1)
        let request = try XCTUnwrap(capturedRequests.first)
        XCTAssertEqual(request.conversationID, conversationID)
        XCTAssertEqual(request.provider.id, provider.id)
        XCTAssertEqual(request.model, selectionSnapshot.resourceID)
        XCTAssertNil(request.params)
        XCTAssertNil(request.replyTo)

        await store.finish()
    }

    func testHistoryResumeKeepsSendingStateWhenSessionUnavailable() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Question",
            createdAt: Date(),
            updatedAt: Date()
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { id , _, _ in
                XCTAssertEqual(id, conversationID)
                return [userMessage]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "gpt",
            params: nil,
            updatedAt: Date()
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: {
                llmSelection
            },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: llmSelection, provider: provider)
            }
        )

        let conversationsClient = ConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in conversationID },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { id, state, _ in
                XCTAssertEqual(id, conversationID)
                _ = state
            },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { id in
                XCTAssertEqual(id, conversationID)
                return ConversationSnapshot(
                    id: conversationID,
                    title: nil,
                    createdAt: Date(),
                    lastActivityAt: Date(),
                    state: .idle,
                    isDeleted: false
                )
            },
            listOrderedByActivity: { [] }
        )

        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in
                throw InferenceSessionsError.sessionUnavailable(.llm)
            },
            edit: { _ in },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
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
                hasRequestedPrimarySync: true,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.messages = messagesClient
            $0.chatSelection = selectionClient
            $0.conversations = conversationsClient
            $0.serverBackedMessageFacet = facetClient
            $0.chatSettings = .testValue
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.presentedError = nil
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }

        await store.finish()
    }

    func testHistoryResumeSkipsWhenSessionNotConnected() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Question",
            createdAt: Date(),
            updatedAt: Date()
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { id , _, _ in
                XCTAssertEqual(id, conversationID)
                return [userMessage]
            },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "gpt",
            params: nil,
            updatedAt: Date()
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { llmSelection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: llmSelection, provider: provider)
            }
        )

        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in
                throw InferenceSessionsError.sessionNotConnected(.llm)
            },
            edit: { _ in },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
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
                hasRequestedPrimarySync: true,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.messages = messagesClient
            $0.chatSelection = selectionClient
            $0.conversations = .testValue
            $0.serverBackedMessageFacet = facetClient
            $0.chatSettings = .testValue
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }

        await store.finish()
    }

    func testHistorySyncDoesNotStartResponseWhenLastMessageIsAssistant() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let now = Date()

        let assistantTrailing = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .assistant,
            text: "Already answered",
            createdAt: now,
            updatedAt: now
        )

        let userMessage = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 0,
            role: .user,
            text: "Question",
            createdAt: now.addingTimeInterval(-10),
            updatedAt: now.addingTimeInterval(-10)
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _ , _, _ in [userMessage, assistantTrailing] },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let conversationsClient = ConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _ in },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { _ in
                ConversationSnapshot(
                    id: conversationID,
                    title: nil,
                    createdAt: now,
                    lastActivityAt: now,
                    state: .idle
                )
            },
            listOrderedByActivity: { [] }
        )

        let selectionSnapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model-x",
            params: nil,
            updatedAt: now
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selectionSnapshot },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selectionSnapshot, provider: provider)
            }
        )

        let submitExpectation = expectation(description: "submit should not be called")
        submitExpectation.isInverted = true

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                submitExpectation.fulfill()
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            edit: { _ in },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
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
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }

        await fulfillment(of: [submitExpectation], timeout: 1.0)

        await store.finish()
    }

    func testHistorySyncSkipsResumeWhenConnectionUnavailable() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let now = Date()
        let pendingUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Pending",
            createdAt: now,
            updatedAt: now
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _, _, _ in [pendingUser] },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let conversationsClient = ConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _ in },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { _ in
                ConversationSnapshot(
                    id: conversationID,
                    title: nil,
                    createdAt: now,
                    lastActivityAt: now,
                    state: .idle
                )
            },
            listOrderedByActivity: { [] }
        )

        let selectionSnapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model-x",
            params: nil,
            updatedAt: now
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selectionSnapshot },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selectionSnapshot, provider: provider)
            }
        )

        let submitExpectation = expectation(description: "submit should not be called when disconnected")
        submitExpectation.isInverted = true

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                submitExpectation.fulfill()
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            edit: { _ in },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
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
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }

        await fulfillment(of: [submitExpectation], timeout: 1.0)

        await store.finish()
    }

    func testHistorySyncSkipsResumeWhenProviderDiffers() async {
        let conversationID = UUID()

        let now = Date()
        let pendingUser = MessageSnapshot(
            id: UUID(),
            conversationId: conversationID,
            seq: 1,
            role: .user,
            text: "Pending",
            createdAt: now,
            updatedAt: now
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { _, _, _ in [pendingUser] },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let conversationsClient = ConversationsClient(
            importConversation: { _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _ in },
            setDeletionState: { _, _ in },
            deletionState: { _ in nil },
            snapshot: { _ in
                ConversationSnapshot(
                    id: conversationID,
                    title: nil,
                    createdAt: now,
                    lastActivityAt: now,
                    state: .idle
                )
            },
            listOrderedByActivity: { [] }
        )

        let differentProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Other",
            baseURL: "https://example.com"
        )

        let selectionSnapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model-x",
            params: nil,
            updatedAt: now
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selectionSnapshot },
            llmProvider: { differentProvider },
            llmContext: {
                LlmSelectionContext(selection: selectionSnapshot, provider: differentProvider)
            }
        )

        let submitExpectation = expectation(description: "submit should not be called for provider mismatch")
        submitExpectation.isInverted = true

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                submitExpectation.fulfill()
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            edit: { _ in },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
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
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
            $0.storageClient = emptyStorageClient()
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isFlushInFlight = true
        }

        await store.receive(._flushResolved(conversationID)) {
            $0.isFlushInFlight = false
        }

        await fulfillment(of: [submitExpectation], timeout: 1.0)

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
            createMessage: { _ in },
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
            deleteMessage: { _ in },
        ),
        lastResource: .unimplemented
    )
}
