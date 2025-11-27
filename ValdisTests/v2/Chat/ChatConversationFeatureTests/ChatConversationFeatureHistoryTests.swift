import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureHistoryTests: XCTestCase {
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
            orderedMessages: { _ in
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
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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
            $0.chat = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
            $0.localMessageFacet = LocalMessageFacetClient(
                ingest: { _ in },
                startResponse: { request in
                    startRequests.withValue { $0.append(request) }
                },
                submit: { _ in }
            )
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
        }

        await store.send(.retryActiveInference) {
            $0.presentedError = nil
        }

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
            $0.chat = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.presentedError = nil
            state.historyPhase = .idle
        }

        await store.finish()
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
            orderedMessages: { id in
                XCTAssertEqual(id, conversationID)
                return [initialUser, assistantMessage, userTrailing]
            },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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
            updateState: { _, _ in },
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
            resumeResponse: { request in
                await resumeRecorder.record(request)
                resumeExpectation.fulfill()
            },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                cancelledInferenceTask(itemsEvent: itemsEvent)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: UUID(),
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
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
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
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
            orderedMessages: { id in
                XCTAssertEqual(id, conversationID)
                return [userMessage]
            },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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
            updateState: { id, state in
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

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _ in
                throw ChatClientError.sessionUnavailable(conversationID: conversationID)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: conversationID,
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
        )

        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in
                throw ChatClientError.sessionUnavailable(conversationID: conversationID)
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
                hasRequestedPrimarySync: true,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.messages = messagesClient
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.conversations = conversationsClient
            $0.serverBackedMessageFacet = facetClient
            $0.chatSettings = .testValue
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.presentedError = nil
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
            orderedMessages: { id in
                XCTAssertEqual(id, conversationID)
                return [userMessage]
            },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _ in
                throw ChatClientError.sessionNotConnected(conversationID: conversationID)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: conversationID,
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
        )

        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in
                throw ChatClientError.sessionNotConnected(conversationID: conversationID)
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
                hasRequestedPrimarySync: true,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.messages = messagesClient
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.conversations = .testValue
            $0.serverBackedMessageFacet = facetClient
            $0.chatSettings = .testValue
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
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
            orderedMessages: { _ in [userMessage, assistantTrailing] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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
            updateState: { _, _ in },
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
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                cancelledInferenceTask(itemsEvent: itemsEvent)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: conversationID,
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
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
            $0.chat = chatClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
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
            orderedMessages: { _ in [pendingUser] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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
            updateState: { _, _ in },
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
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                cancelledInferenceTask(itemsEvent: itemsEvent)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: conversationID,
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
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
            $0.chat = chatClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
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
            orderedMessages: { _ in [pendingUser] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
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
            updateState: { _, _ in },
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
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                cancelledInferenceTask(itemsEvent: itemsEvent)
            },
            resume: { _ in
                Task {
                    .cancelled(
                        ConversationResponseCancelledEvent(
                            conversationID: conversationID,
                            responseID: UUID(),
                            updatedAt: Date()
                        )
                    )
                }
            },
            cancelActive: { _ in },
            requiresConnection: { _ in true },
            reset: {}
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
            $0.chat = chatClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
        }

        await fulfillment(of: [submitExpectation], timeout: 1.0)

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
            $0.chat = .testValue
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
            $0.chat = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
            $0.history = HistoryClient(
                syncConversation: { _ in
                    historySyncCount.withValue { $0 += 1 }
                    return .success
                },
                state: { _ in .initial }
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
