import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
extension ChatConversationFeatureHistoryTests {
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
            submitItemsCreate: { request in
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
                shouldCreateServerResponseAfterHistorySync: true,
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
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub(
                cursor: HistorySyncCursor(
                    lastUpdatedAt: userTrailing.updatedAt,
                    lastMessageID: userTrailing.id
                )
            )
            $0.appSettings = AppSettingsDependency.live(
                store: Store(
                    initialState: AppSettingsFeature.State(useMacInferenceSettingsForServerBacked: false)
                ) {
                    AppSettingsFeature()
                }
            )
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isSending = false
            state.shouldCreateServerResponseAfterHistorySync = false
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

    func testHistorySyncStartsResponseAfterTransientReconnect() async throws {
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

        let messagesClient = MessagesClient(
            importMessage: { _ in },
            importMessages: { _ in },
            upsert: { _ in },
            snapshot: { _ in nil },
            updateText: { _, _, _ in nil },
            markDeletedAfter: { _, _ in [] },
            orderedMessages: { id , _, _ in
                XCTAssertEqual(id, conversationID)
                return [userTrailing]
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

        let resumeExpectation = expectation(description: "resume called after reconnect")
        let resumeRecorder = ResumeRecorder()

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submitItemsCreate: { request in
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
                hasRequestedPrimarySync: true,
                shouldCreateServerResponseAfterHistorySync: true,
                connectionState: .connected,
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
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub(
                cursor: HistorySyncCursor(
                    lastUpdatedAt: userTrailing.updatedAt,
                    lastMessageID: userTrailing.id
                )
            )
        }

        await store.send(.sessionEvent(.disconnected(.init(reason: nil, willRetry: true)))) {
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.presentedError = nil
            $0.isFlushInFlight = false
            $0.connectionState = .connecting
            $0.shouldCreateServerResponseAfterHistorySync = true
        }

        await store.send(.sessionEvent(.connected)) {
            $0.isSessionConnected = true
            $0.presentedError = nil
            $0.hasRequestedPrimarySync = true
            $0.connectionState = .connected
            $0.shouldCreateServerResponseAfterHistorySync = true
        }

        await store.receive(.delegate(.requestPrimarySync))

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isSending = false
            state.shouldCreateServerResponseAfterHistorySync = false
        }

        await fulfillment(of: [resumeExpectation], timeout: 1.0)

        let capturedRequests = await resumeRecorder.all()
        XCTAssertEqual(capturedRequests.count, 1)
        XCTAssertEqual(capturedRequests.first?.conversationID, conversationID)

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
            submitItemsCreate: { _ in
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
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub(
                cursor: HistorySyncCursor(
                    lastUpdatedAt: userMessage.updatedAt,
                    lastMessageID: userMessage.id
                )
            )
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.presentedError = nil
            state.isSending = false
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
            submitItemsCreate: { _ in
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
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub(
                cursor: HistorySyncCursor(
                    lastUpdatedAt: userMessage.updatedAt,
                    lastMessageID: userMessage.id
                )
            )
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.historyPhase = .idle
            state.isSending = false
        }

        await store.finish()
    }

}
