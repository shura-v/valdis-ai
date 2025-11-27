import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureFlushTests: XCTestCase {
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
                bufferedMessages: [firstMessageID: buffered],
                nextBufferedOrder: 1,
                historyPhase: .idle,
                sessionState: sessionState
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
}
