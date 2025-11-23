import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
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
                activeProvider: provider,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = DateGenerator { fixedDate }
        }

        await store.send(.sendText("Hello")) {
            $0.nextBufferedOrder = 1
            $0.bufferedMessages[messageID] = .init(
                id: messageID,
                conversationId: conversationID,
                payload: .init(text: "Hello", id: messageID),
                order: 1,
                createdAt: fixedDate
            )
            $0.isSending = true
            $0.lastSentMessageId = messageID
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
            $0.bufferedMessages = [:]
            $0.isSending = false
            $0.lastSentMessageId = nil
        }

        await store.finish()
    }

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
                activeProvider: provider,
                historyPhase: .idle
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

    func testLocalFlushKeepsModeIdleWhenConnected() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Local",
            baseURL: "http://localhost"
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "llama",
            params: nil,
            updatedAt: Date()
        )
        let bufferedMessageId = UUID()
        let buffered = ChatConversationFeature.State.BufferedMessage(
            id: bufferedMessageId,
            conversationId: conversationID,
            payload: .init(text: "Hello", id: bufferedMessageId),
            order: 0,
            createdAt: Date()
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )

        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { _ in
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
            requiresConnection: { _ in false },
            reset: {}
        )

        let localFacet = LocalMessageFacetClient(
            ingest: { _ in },
            startResponse: { _ in },
            submit: { _ in },
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            orderedMessages: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                
                activeConversationId: conversationID,
                activeProvider: provider,
                bufferedMessages: [bufferedMessageId: buffered],
                nextBufferedOrder: 1,
                isSessionConnected: true,
                hasRequestedPrimarySync: true,
                isFlushInFlight: false,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.localMessageFacet = localFacet
            $0.serverBackedMessageFacet = .testValue
            $0.messages = messagesClient
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await store.receive(._localSubmissionFinished(conversationID, [bufferedMessageId])) { state in
            state.isFlushInFlight = false
            state.bufferedMessages = [:]
            state.presentedError = nil
        }

        await store.finish()
    }

    func testLocalFlushReleasesGateBeforeInferenceCompletes() async {
        let conversationID = UUID()
        let firstMessageID = UUID()
        let secondMessageID = UUID()
        let firstResponseID = UUID()
        let secondResponseID = UUID()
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
        let timestamp = Date()
        let buffered = ChatConversationFeature.State.BufferedMessage(
            id: firstMessageID,
            conversationId: conversationID,
            payload: .init(text: "Hello", id: firstMessageID),
            order: 1,
            createdAt: timestamp
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )

        let ingestRequests = LockIsolated<[LocalMessageRequest]>([])
        let startRequests = LockIsolated<[LocalMessageRequest]>([])
        let startContinuations = LockIsolated<[CheckedContinuation<Void, Error>]>([])

        let localFacet = LocalMessageFacetClient(
            ingest: { request in
                ingestRequests.withValue { $0.append(request) }
            },
            startResponse: { request in
                startRequests.withValue { $0.append(request) }
                try await withCheckedThrowingContinuation { continuation in
                    startContinuations.withValue { $0.append(continuation) }
                }
            },
            submit: { _ in }
        )

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            orderedMessages: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in }
        )

        let uuidValues = LockIsolated([firstResponseID, secondMessageID, secondResponseID, UUID()])

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                activeProvider: provider,
                bufferedMessages: [firstMessageID: buffered],
                nextBufferedOrder: 1,
                historyPhase: .idle
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = .testValue
            $0.history = .noop
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = localFacet
            $0.messages = messagesClient
            $0.chatSettings = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = DateGenerator { timestamp }
        }

        await store.send(.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(._localSubmissionFinished(conversationID, [firstMessageID])) {
            $0.isFlushInFlight = false
            $0.bufferedMessages = [:]
            $0.presentedError = nil
        }

        XCTAssertEqual(ingestRequests.withValue { $0.count }, 1)
        XCTAssertEqual(startRequests.withValue { $0.count }, 1)

        await store.send(.sendText("Follow up")) {
            $0.nextBufferedOrder = 2
            $0.bufferedMessages[secondMessageID] = .init(
                id: secondMessageID,
                conversationId: conversationID,
                payload: .init(text: "Follow up", id: secondMessageID),
                order: 2,
                createdAt: timestamp
            )
            $0.isSending = false
            $0.lastSentMessageId = nil
        }

        await store.receive(.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(._localSubmissionFinished(conversationID, [secondMessageID])) {
            $0.isFlushInFlight = false
            $0.bufferedMessages = [:]
            $0.presentedError = nil
        }

        XCTAssertEqual(ingestRequests.withValue { $0.count }, 2)
        XCTAssertEqual(startRequests.withValue { $0.count }, 2)

        startContinuations.withValue { continuations in
            while continuations.isEmpty == false {
                continuations.removeFirst().resume(returning: ())
            }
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

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                
                activeConversationId: conversationID,
                activeProvider: provider,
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
                activeProvider: provider,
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
                activeProvider: provider,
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

    func testFlushSkipsWhenSessionNotConnected() async {
        let conversationID = UUID()
        let messageID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let bufferedMessage = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: ConversationItemsCreateEvent.Item(text: "Hi", id: messageID),
            order: 0,
            createdAt: Date()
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

        let initialState = ChatConversationFeature.State(
            
            activeConversationId: conversationID,
            activeProvider: provider,
            bufferedMessages: [bufferedMessage.id: bufferedMessage],
            nextBufferedOrder: 1,
            isSessionConnected: true,
            hasRequestedPrimarySync: true
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.serverBackedMessageFacet = facetClient
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
            $0.chatSettings = .testValue
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await store.receive(._flushDeferred(conversationID)) { state in
            state.isFlushInFlight = false
            state.presentedError = nil
        }

        await store.finish()
    }

    func testFlushUsesSessionStateWhenLocalFlagStale() async {
        let conversationID = UUID()
        let messageID = UUID()

        let bufferedMessage = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: ConversationItemsCreateEvent.Item(text: "Hi", id: messageID),
            order: 0,
            createdAt: Date()
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: {
                RoleSelectionSnapshot(
                    instanceId: UUID(),
                    resourceID: "gpt",
                    params: nil,
                    updatedAt: Date()
                )
            },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(
                    selection: RoleSelectionSnapshot(
                        instanceId: UUID(),
                        resourceID: "gpt",
                        params: nil,
                        updatedAt: Date()
                    ),
                    provider: provider
                )
            }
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

        let submissions = LockIsolated<[ServerBackedMessageSubmitRequest]>([])
        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                submissions.withValue { $0.append(request) }
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            resumeResponse: { _ in },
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
            failure: nil
        )

        let initialState = ChatConversationFeature.State(
            
            activeConversationId: conversationID,
            activeProvider: provider,
            bufferedMessages: [bufferedMessage.id: bufferedMessage],
            nextBufferedOrder: 1,
            isSessionConnected: false,
            hasRequestedPrimarySync: true,
            connectionState: .failed,
            sessionState: sessionState
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.serverBackedMessageFacet = facetClient
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
            $0.chatSettings = .testValue
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await store.receive(._serverSubmissionFinished(conversationID, [messageID])) { state in
            state.isFlushInFlight = false
            state.presentedError = nil
            state.bufferedMessages.removeValue(forKey: messageID)
        }

        XCTAssertEqual(submissions.value.count, 1)
        XCTAssertEqual(submissions.value.first?.items.map(\.id), [messageID])
        await store.finish()
    }

    func testFlushSubmitsEvenWhenConversationMarkedStreaming() async {
        let conversationID = UUID()
        let messageID = UUID()

        let bufferedMessage = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: ConversationItemsCreateEvent.Item(text: "Hi", id: messageID),
            order: 0,
            createdAt: Date()
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: {
                RoleSelectionSnapshot(
                    instanceId: UUID(),
                    resourceID: "gpt",
                    params: nil,
                    updatedAt: Date()
                )
            },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(
                    selection: RoleSelectionSnapshot(
                        instanceId: UUID(),
                        resourceID: "gpt",
                        params: nil,
                        updatedAt: Date()
                    ),
                    provider: provider
                )
            }
        )

        let submitCalled = LockIsolated(false)
        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                submitCalled.setValue(true)
                return cancelledInferenceTask(itemsEvent: itemsEvent)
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

        let submissions = LockIsolated<[ServerBackedMessageSubmitRequest]>([])
        let facetClient = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                submissions.withValue { $0.append(request) }
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let initialState = ChatConversationFeature.State(
            
            activeConversationId: conversationID,
            activeProvider: provider,
            bufferedMessages: [bufferedMessage.id: bufferedMessage],
            nextBufferedOrder: 1,
            isSessionConnected: true,
            hasRequestedPrimarySync: true
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.serverBackedMessageFacet = facetClient
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
            $0.chatSettings = .testValue
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await store.receive(._serverSubmissionFinished(conversationID, [messageID])) { state in
            state.isFlushInFlight = false
            state.presentedError = nil
            state.bufferedMessages.removeValue(forKey: messageID)
        }

        XCTAssertEqual(submissions.value.count, 1)
        XCTAssertEqual(submissions.value.first?.items.map(\.id), [messageID])
        await store.finish()
    }

    func testFlushBufferedMessagesAfterReconnectSubmits() async {
        let conversationID = UUID()
        let messageID = UUID()
        let now = Date()

        let bufferedMessage = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: ConversationItemsCreateEvent.Item(text: "Hi again", id: messageID),
            order: 0,
            createdAt: now
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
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
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selectionSnapshot, provider: provider)
            }
        )

        let recorder = SubmitRecorder()
        let submitExpectation = expectation(description: "submit after reconnect")

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                await recorder.record(request)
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

        let historyClient = HistoryClient(
            syncConversation: { _ in .success },
            state: { _ in .initial }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                
                activeConversationId: conversationID,
                activeProvider: provider,
                bufferedMessages: [messageID: bufferedMessage],
                nextBufferedOrder: 1,
                isSessionConnected: false,
                hasRequestedPrimarySync: false,
                historyPhase: .idle
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.conversations = .testValue
            $0.messages = .testValue
            $0.history = historyClient
            $0.uuid = .incrementing
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await store.receive(._flushDeferred(conversationID)) { state in
            state.isFlushInFlight = false
            state.presentedError = nil
        }

        await store.send(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.connectionState = .connected
            state.presentedError = nil
            state.hasRequestedPrimarySync = true
            state.historyPhase = .syncing
        }

        await store.receive(.delegate(.requestPrimarySync))

        await store.receive(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await fulfillment(of: [submitExpectation], timeout: 1.0)

        await store.receive(._serverSubmissionFinished(conversationID, [messageID])) { state in
            state.isFlushInFlight = false
            state.presentedError = nil
            state.bufferedMessages.removeValue(forKey: messageID)
        }

        await store.finish()

        let requests = await recorder.all()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.items.map(\.id), [messageID])
    }

    func testFlushResolvesWhenBufferedMessagesAlreadyPersisted() async {
        let conversationID = UUID()
        let messageID = UUID()

        let bufferedMessage = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: ConversationItemsCreateEvent.Item(text: "Hi", id: messageID),
            order: 0,
            createdAt: Date()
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

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            orderedMessages: { _ in [storedSnapshot] },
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
                    createdAt: Date(),
                    lastActivityAt: Date(),
                    state: .idle
                )
            },
            listOrderedByActivity: { [] }
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: {
                RoleSelectionSnapshot(
                    instanceId: UUID(),
                    resourceID: "gpt",
                    params: nil,
                    updatedAt: Date()
                )
            },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(
                    selection: RoleSelectionSnapshot(
                        instanceId: UUID(),
                        resourceID: "gpt",
                        params: nil,
                        updatedAt: Date()
                    ),
                    provider: provider
                )
            }
        )

        let submitCalled = LockIsolated(false)
        let chatClient = ChatClient(
            setConversationContext: { _, _, _ in },
            submit: { itemsEvent in
                submitCalled.setValue(true)
                return cancelledInferenceTask(itemsEvent: itemsEvent)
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
                XCTFail("submit should not be called when buffered messages already persisted")
                return ServerBackedMessageSubmitResult(messageIDs: [])
            },
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let initialState = ChatConversationFeature.State(
            
            activeConversationId: conversationID,
            activeProvider: provider,
            bufferedMessages: [bufferedMessage.id: bufferedMessage],
            nextBufferedOrder: 1,
            isSessionConnected: true,
            hasRequestedPrimarySync: true
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.serverBackedMessageFacet = facetClient
            $0.localMessageFacet = .testValue
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.chatSettings = .testValue
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
            state.presentedError = nil
        }

        await store.receive(._pruneBuffered(conversationID, [messageID])) { state in
            state.bufferedMessages = [:]
        }

        await store.receive(._flushResolved(conversationID)) { state in
            state.isFlushInFlight = false
            state.presentedError = nil
        }

        XCTAssertFalse(submitCalled.value)
        await store.finish()
    }

    func testSessionConnectedDoesNotTriggerDuplicateHistorySync() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )

        let historySyncCount = LockIsolated(0)

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                
                activeConversationId: conversationID,
                activeProvider: provider,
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
                activeProvider: provider,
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
            $0.chat = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.messages = .testValue
            $0.conversations = .testValue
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
                activeProvider: provider,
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
            $0.chat = .testValue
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

    func testReconnectFlushesTempMessagesAndPromotesDurable() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )
        let selectionSnapshot = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model-x",
            params: .init(maxContextMessages: 16),
            updatedAt: Date()
        )

        let messageID = UUID(uuidString: "00000000-0000-0000-0000-000000000111")!
        let firstResponseID = UUID(uuidString: "00000000-0000-0000-0000-000000000222")!
        let secondResponseID = UUID(uuidString: "00000000-0000-0000-0000-000000000333")!
        let uuidValues = LockIsolated([messageID, firstResponseID, secondResponseID])

        let historySyncCount = LockIsolated(0)
        let submitCount = LockIsolated(0)

        var messagesClient = MessagesClient.testValue
        messagesClient.orderedMessages = { _ in [] }

        let selectionClient = ChatSelectionClient(
            llmSelection: { selectionSnapshot },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selectionSnapshot, provider: provider)
            }
        )

        var serverFacet = ServerBackedMessageFacetClient.testValue
        serverFacet.submit = { request in
            submitCount.withValue { $0 += 1 }
            XCTAssertEqual(request.items.map(\.id), [messageID])
            return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
        }

        let historyClient = HistoryClient(
            syncConversation: { id in
                XCTAssertEqual(id, conversationID)
                historySyncCount.withValue { $0 += 1 }
                return .success
            },
            state: { _ in .initial }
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

        var initialState = ChatConversationFeature.State()
        initialState.activeConversationId = conversationID
        initialState.activeProvider = provider
        initialState.historyPhase = .idle
        initialState.connectionState = .connecting
        initialState.isSessionConnected = false
        initialState.hasRequestedPrimarySync = false

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let store = TestStore(
            initialState: initialState
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.history = historyClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.messages = messagesClient
            $0.conversations = .testValue
            $0.chatSettings = .testValue
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = DateGenerator { fixedDate }
        }

        await store.send(.sendText("Hello temp")) {
            $0.nextBufferedOrder = 1
            $0.bufferedMessages[messageID] = .init(
                id: messageID,
                conversationId: conversationID,
                payload: .init(text: "Hello temp", id: messageID),
                order: 1,
                createdAt: fixedDate
            )
            $0.isSending = true
            $0.lastSentMessageId = messageID
        }

        await store.receive(.flushBufferedMessages) {
            $0.isFlushInFlight = true
            $0.presentedError = nil
        }

        await store.receive(._flushDeferred(conversationID)) {
            $0.presentedError = nil
            $0.isFlushInFlight = false
        }

        let connectedState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        await store.send(.sessionConnectivityChanged(connectedState)) {
            $0.sessionState = connectedState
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
            $0.presentedError = nil
            $0.isFlushInFlight = true
            $0.isSending = false
            $0.lastSentMessageId = nil
        }

        await store.receive(._serverSubmissionFinished(conversationID, [messageID])) {
            $0.isFlushInFlight = false
            $0.presentedError = nil
            $0.bufferedMessages = [:]
            $0.isSending = false
            $0.lastSentMessageId = nil
        }

        XCTAssertEqual(historySyncCount.value, 1)
        XCTAssertEqual(submitCount.value, 1)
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
                activeProvider: provider,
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
                activeProvider: provider,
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
                activeProvider: provider,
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
            $0.chat = .testValue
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

    func testServerBackedSubmitFailureSurfacesError() async {
        struct HandshakeError: Error, CustomStringConvertible {
            var description: String { "Handshake failed" }
        }

        let conversationID = UUID()
        let messageID = UUID()
        let item = ConversationItemsCreateEvent.Item(text: "Hello", id: messageID)

        let buffered = ChatConversationFeature.State.BufferedMessage(
            id: messageID,
            conversationId: conversationID,
            payload: item,
            order: 0,
            createdAt: Date()
        )

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
        let error = HandshakeError()

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in throw error },
            resumeResponse: { _ in },
            handleMessageCreated: { _ in },
            handleMessageUpdated: { _ in },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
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

        let initialState = ChatConversationFeature.State(
            
            activeConversationId: conversationID,
            activeProvider: provider,
            bufferedMessages: [messageID: buffered],
            nextBufferedOrder: 1,
            isSessionConnected: true,
            hasRequestedPrimarySync: true,
            isFlushInFlight: false
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.conversations = .testValue
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.chat = chatClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

        let rawMessage = String(describing: error)
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedMessage = trimmed.hasSuffix(".") ? trimmed : trimmed + "."

        await store.receive(
            .sessionEvent(.error(RealtimeErrorPayload(message: rawMessage)))
        ) { state in
            state.isSessionConnected = false
            state.hasRequestedPrimarySync = false
            state.isFlushInFlight = false
            state.presentedError = expectedMessage
            state.connectionState = .failed
        }

        await store.finish()
    }
}

private func cancelledInferenceTask(
    itemsEvent: ConversationItemsCreateEvent
) -> Task<LlmResponseResult, Error> {
    Task {
        let responseID = itemsEvent.create_response?.response_id ?? UUID()
        return .cancelled(
            ConversationResponseCancelledEvent(
                conversationID: itemsEvent.conversation_id,
                responseID: responseID,
                updatedAt: Date()
            )
        )
    }
}

private actor SubmitRecorder {
    private var requests: [ServerBackedMessageSubmitRequest] = []

    func record(_ request: ServerBackedMessageSubmitRequest) {
        requests.append(request)
    }

    func all() -> [ServerBackedMessageSubmitRequest] {
        requests
    }
}

private actor ResumeRecorder {
    private var requests: [ServerBackedResponseResumeRequest] = []

    func record(_ request: ServerBackedResponseResumeRequest) {
        requests.append(request)
    }

    func all() -> [ServerBackedResponseResumeRequest] {
        requests
    }
}
