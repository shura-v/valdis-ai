import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
extension ChatConversationFeatureHistoryTests {
    func testHistoryResumeOmitsModelAndParamsWhenMacInferenceSettingsEnabled() async throws {
        let conversationID = UUID()
        let now = Date()
        let provider = makeServerBackedProvider()
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "client-model",
            params: LLMParams(maxPromptTokens: 512),
            updatedAt: now
        )

        let resumeRecorder = ResumeRecorder()
        let resumeExpectation = expectation(description: "resume called")
        let store = makeHistoryResumeStore(
            conversationID: conversationID,
            provider: provider,
            selection: selection,
            appSettingsStore: Store(
                initialState: AppSettingsFeature.State(
                    useMacInferenceSettingsForServerBacked: true,
                    globalSystemPrompt: "client-global-prompt"
                )
            ) {
                AppSettingsFeature()
            },
            resumeExpectation: resumeExpectation,
            resumeRecorder: resumeRecorder
        )

        await store.send(._historySyncFinished(conversationID, .success)) {
            $0.historyPhase = .idle
            $0.isSending = false
            $0.shouldCreateServerResponseAfterHistorySync = false
        }
        await fulfillment(of: [resumeExpectation], timeout: 1.0)

        let requests = await resumeRecorder.all()
        XCTAssertEqual(requests.count, 1)
        XCTAssertNil(requests.first?.model)
        XCTAssertNil(requests.first?.params)
        XCTAssertNil(requests.first?.globalSystemPrompt)

        await store.finish()
    }

    func testHistoryResumeSendsModelAndParamsWhenMacInferenceSettingsDisabled() async throws {
        let conversationID = UUID()
        let now = Date()
        let provider = makeServerBackedProvider()
        let selectionParams = LLMParams(maxPromptTokens: 1024)
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "client-model",
            params: selectionParams,
            updatedAt: now
        )

        let resumeRecorder = ResumeRecorder()
        let resumeExpectation = expectation(description: "resume called")
        let store = makeHistoryResumeStore(
            conversationID: conversationID,
            provider: provider,
            selection: selection,
            appSettingsStore: Store(
                initialState: AppSettingsFeature.State(
                    useMacInferenceSettingsForServerBacked: false,
                    globalSystemPrompt: "client-global-prompt"
                )
            ) {
                AppSettingsFeature()
            },
            resumeExpectation: resumeExpectation,
            resumeRecorder: resumeRecorder
        )

        await store.send(._historySyncFinished(conversationID, .success)) {
            $0.historyPhase = .idle
            $0.isSending = false
            $0.shouldCreateServerResponseAfterHistorySync = false
        }
        await fulfillment(of: [resumeExpectation], timeout: 1.0)

        let requests = await resumeRecorder.all()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.model, "client-model")
        XCTAssertEqual(requests.first?.params, selectionParams)
        XCTAssertEqual(requests.first?.globalSystemPrompt, "client-global-prompt")

        await store.finish()
    }

    func testHistoryResumeFailsWhenMacInferenceSettingsDisabledAndModelMissing() async throws {
        let conversationID = UUID()
        let now = Date()
        let provider = makeServerBackedProvider()
        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: provider.id,
            resourceID: "",
            params: LLMParams(maxPromptTokens: 256),
            updatedAt: now
        )

        let resumeRecorder = ResumeRecorder()
        let resumeExpectation = expectation(description: "resume should not be called")
        resumeExpectation.isInverted = true
        let store = makeHistoryResumeStore(
            conversationID: conversationID,
            provider: provider,
            selection: selection,
            appSettingsStore: Store(
                initialState: AppSettingsFeature.State(useMacInferenceSettingsForServerBacked: false)
            ) {
                AppSettingsFeature()
            },
            resumeExpectation: resumeExpectation,
            resumeRecorder: resumeRecorder
        )

        await store.send(._historySyncFinished(conversationID, .success)) {
            $0.historyPhase = .idle
            $0.isSending = false
            $0.shouldCreateServerResponseAfterHistorySync = false
        }
        await store.receive(._localOperationFailed(AppError(code: .inference(.modelSelectionMissing)))) {
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.shouldCreateServerResponseAfterHistorySync = false
            $0.presentedAppError = AppError(code: .inference(.modelSelectionMissing))
            $0.presentedError = AppError(code: .inference(.modelSelectionMissing)).userFacingMessage
            $0.isFlushInFlight = false
            $0.connectionState = .failed
        }
        await fulfillment(of: [resumeExpectation], timeout: 0.2)

        let requests = await resumeRecorder.all()
        XCTAssertTrue(requests.isEmpty)

        await store.finish()
    }
}

@MainActor
private extension ChatConversationFeatureHistoryTests {
    func makeHistoryResumeStore(
        conversationID: UUID,
        provider: ProviderSnapshot,
        selection: RoleSelectionSnapshot<LLMParams>,
        appSettingsStore: StoreOf<AppSettingsFeature>,
        resumeExpectation: XCTestExpectation,
        resumeRecorder: ResumeRecorder
    ) -> TestStore<ChatConversationFeature.State, ChatConversationFeature.Action> {
        let now = Date()
        let pendingUser = MessageSnapshot(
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
            orderedMessages: { _, _, _ in [pendingUser] },
            historySnapshots: { _ in [] },
            latestMessages: { _, _ in [] },
            deleteConversation: { _ in },
            delete: { _ in },
            softDelete: { _, _ in }
        )

        let conversationsClient = ConversationsClient(
            importConversation: { _, _ in },
            importConversations: { _ in },
            create: { _, _, _ in UUID() },
            createWithId: { _, _, _, _ in },
            upsert: { _ in },
            rename: { _, _ in nil },
            delete: { _ in nil },
            markActivity: { _, _ in },
            updateState: { _, _, _, _ in },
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

        let selectionClient = ChatSelectionClient(
            llmSelection: { selection },
            llmProvider: { provider },
            llmContext: {
                LlmSelectionContext(selection: selection, provider: provider)
            }
        )

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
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

        return TestStore(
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
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = messagesClient
            $0.conversations = conversationsClient
            $0.history = .noop
            $0.capabilitySessions = .noop
            $0.historySyncStateClient = HistoryResumeSyncStateClientStub(
                cursor: HistorySyncCursor(
                    lastUpdatedAt: pendingUser.updatedAt,
                    lastMessageID: pendingUser.id
                )
            )
            $0.appSettings = AppSettingsDependency.live(store: appSettingsStore)
        }
    }

    func makeServerBackedProvider() -> ProviderSnapshot {
        ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com"
        )
    }
}
