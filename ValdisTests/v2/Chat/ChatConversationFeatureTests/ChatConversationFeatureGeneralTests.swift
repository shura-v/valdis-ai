import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureGeneralTests: XCTestCase {
    func testLocalSendBindsResponseToValidatedProvider() async {
        let provider = ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Local", baseURL: "http://localhost")
        let selection = RoleSelectionSnapshot<LLMParams>(instanceId: provider.id, resourceID: "model-a", params: nil, updatedAt: .now)
        let conversationID = UUID()
        let messageID = UUID()
        let responses = LockIsolated<[LocalMessageRequest]>([])
        let ingestedProvider = LockIsolated<ProviderSnapshot?>(nil)
        let store = TestStore(initialState: ChatConversationFeature.State(activeConversationId: conversationID)) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection.llmContext = { .init(selection: selection, provider: provider) }
            $0.localMessageFacet.ingest = { request in ingestedProvider.withValue { $0 = request.expectedProvider } }
            $0.localMessageFacet.startResponse = { request in responses.withValue { $0.append(request) } }
            $0.capabilitySessions = .noop
            $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
            $0.uuid = IdGenerator { messageID }
        }
        await store.send(.sendText("Hello")) { $0.sendValidationState = .validating }
        await store.receive(._sendTextValidated("Hello", provider: provider, selection: selection)) {
            $0.sendValidationState = .accepted
        }
        await store.receive(._localSubmissionFinished(conversationID, [messageID]))
        await store.finish()
        XCTAssertEqual(ingestedProvider.value, provider)
        XCTAssertEqual(responses.withValue { $0.map(\.expectedProvider) }, [provider])
        XCTAssertEqual(responses.withValue { $0.first?.model }, selection.resourceID)
    }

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
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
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
                connectionState: .connected,
                historyPhase: .syncing,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.history = .noop
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = DateGenerator { fixedDate }
        }

        await store.send(.sendText("Hello")) {
            $0.sendValidationState = .validating
        }

        await store.receive(._sendTextValidated("Hello", provider: provider, selection: nil)) {
            $0.sendValidationState = .accepted
            $0.isSending = true
        }

        await store.receive(.requestHistorySyncForResponseCreate) {
            $0.shouldCreateServerResponseAfterHistorySync = true
        }

        await store.receive(.requestHistorySync) {
            $0.hasPendingHistorySyncRequest = true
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

        await store.send(.sessionEvent(.conversationItemAdded(event)))

        await store.finish()
    }

    func testConversationItemAddedAdvancesHistoryCursorForUserMessage() async {
        let conversationID = UUID()
        let messageID = UUID()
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
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let historySync = RecordingHistorySyncStateClient()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.historySyncStateClient = historySync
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

        await store.send(.sessionEvent(.conversationItemAdded(event)))
        await store.finish()

        let saved = await historySync.savedCursors()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.lastMessageID, messageID)
        XCTAssertEqual(saved.first?.lastUpdatedAt, fixedDate)
    }

    func testIsSendingClearsWhenSwitchingConversations() async {
        let conversationID = UUID()
        let nextConversationID = UUID()
        let messageID = UUID()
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
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )
        let uuidValues = LockIsolated([messageID])

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                isSending: true,
                connectionState: .connected,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.history = .noop
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = .constant(Date())
        }

        store.exhaustivity = .off

        await store.send(.setActiveConversation(nextConversationID)) {
            $0.isSending = false
            $0.activeConversationId = nextConversationID
            $0.connectionState = .connecting
            $0.historyPhase = .syncing
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.presentedError = nil
            $0.isFlushInFlight = false
        }
    }

    func testSameActiveConversationStartsToolExecutionStatusObservation() async {
        let conversationID = UUID()
        let toolCallID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .http,
            label: "HTTP",
            baseURL: "http://localhost:11434"
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )
        let stream = AsyncStream<[ToolExecutionStatus]>.makeStream()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                connectionState: .connected,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.history = .noop
            $0.toolExecutionStatus = ToolExecutionStatusClient(
                observe: { id in
                    XCTAssertEqual(id, conversationID)
                    return stream.stream
                }
            )
        }

        await store.send(.setActiveConversation(conversationID))

        stream.continuation.yield([
            ToolExecutionStatus(
                id: toolCallID,
                conversationID: conversationID,
                toolName: WebSearchTool.name,
                displayName: WebSearchTool.displayName,
                startedAt: Date(timeIntervalSince1970: 1)
            )
        ])

        await store.receive(._toolExecutionStatusUpdated([
            ToolExecutionStatus(
                id: toolCallID,
                conversationID: conversationID,
                toolName: WebSearchTool.name,
                displayName: WebSearchTool.displayName,
                startedAt: Date(timeIntervalSince1970: 1)
            )
        ])) {
            $0.activeToolDisplayNames = [WebSearchTool.displayName]
        }

        stream.continuation.yield([])
        await store.receive(._toolExecutionStatusUpdated([]))

        await store.send(.sessionEvent(.responseCompleted(
            ConversationResponseCompletedEvent(
                conversationID: conversationID,
                responseID: UUID(),
                updatedAt: Date(timeIntervalSince1970: 2)
            )
        ))) {
            $0.activeToolDisplayNames = []
        }

        await store.receive(.requestHistorySync)

        stream.continuation.finish()
        await store.finish()
    }

    func testResponseCreatedClearsPreviousToolDisplayNames() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                activeToolDisplayNames: [WebSearchTool.displayName]
            )
        ) {
            ChatConversationFeature()
        }

        await store.send(.sessionEvent(.responseCreated(
            ConversationResponseCreatedEvent(
                conversationID: conversationID,
                responseID: UUID(),
                createdAt: Date(timeIntervalSince1970: 1),
                model: "llm"
            )
        ))) {
            $0.presentedError = nil
            $0.presentedAppError = nil
            $0.activeToolDisplayNames = []
        }
    }

    func testConversationStreamingSnapshotClearsPreviousToolDisplayNames() async {
        let conversationID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1)
        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                conversationState: .idle,
                activeToolDisplayNames: [WebSearchTool.displayName]
            )
        ) {
            ChatConversationFeature()
        }

        await store.send(.conversationSnapshotUpdated(
            ConversationSnapshot(
                id: conversationID,
                title: nil,
                createdAt: timestamp,
                lastActivityAt: timestamp,
                state: .streaming
            )
        )) {
            $0.conversationState = .streaming
            $0.activeToolDisplayNames = []
        }
    }

    func testIsSendingClearsAfterConversationCreationSyncCompletion() async {
        let newConversationID = UUID()
        let messageID = UUID()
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
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )
        let uuidValues = LockIsolated([newConversationID, messageID])
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: nil,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.history = .noop
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = DateGenerator { fixedDate }
        }

        store.exhaustivity = .off

        await store.send(._sendTextValidated("Hello", provider: provider, selection: nil)) {
            $0.activeConversationId = newConversationID
            $0.connectionState = .connecting
            $0.isSending = true
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.isFlushInFlight = false
        }

        let event = ConversationItemAddedEvent(
            conversationID: newConversationID,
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
            $0.presentedError = nil
        }
    }

    func testNewConversationStartsToolExecutionStatusObservation() async {
        let newConversationID = UUID()
        let messageID = UUID()
        let toolCallID = UUID()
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
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )
        let uuidValues = LockIsolated([newConversationID, messageID])
        let stream = AsyncStream<[ToolExecutionStatus]>.makeStream()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: nil,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.history = .noop
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.toolExecutionStatus = ToolExecutionStatusClient(
                observe: { id in
                    XCTAssertEqual(id, newConversationID)
                    return stream.stream
                }
            )
            $0.uuid = IdGenerator {
                uuidValues.withValue { $0.removeFirst() }
            }
            $0.date = .constant(Date(timeIntervalSince1970: 1_700_000_000))
        }

        store.exhaustivity = .off

        await store.send(._sendTextValidated("Hello", provider: provider, selection: nil)) {
            $0.activeConversationId = newConversationID
            $0.connectionState = .connecting
            $0.isSending = true
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.isFlushInFlight = false
        }

        stream.continuation.yield([
            ToolExecutionStatus(
                id: toolCallID,
                conversationID: newConversationID,
                toolName: WebSearchTool.name,
                displayName: WebSearchTool.displayName,
                startedAt: Date(timeIntervalSince1970: 1)
            )
        ])

        await store.receive(._toolExecutionStatusUpdated([
            ToolExecutionStatus(
                id: toolCallID,
                conversationID: newConversationID,
                toolName: WebSearchTool.name,
                displayName: WebSearchTool.displayName,
                startedAt: Date(timeIntervalSince1970: 1)
            )
        ])) {
            $0.activeToolDisplayNames = [WebSearchTool.displayName]
        }

        stream.continuation.finish()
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
            $0.historySyncStateClient = HistorySyncStateClientStub()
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
            $0.isSending = false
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
            $0.historySyncStateClient = HistorySyncStateClientStub()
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

private struct HistorySyncStateClientStub: HistorySyncStateClientType {
    var cursor: HistorySyncCursor = HistorySyncCursor()

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return cursor
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        _ = cursor
        _ = conversationID
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {}

    func hasCompletedInitialSync(for conversationID: UUID) async -> Bool {
        _ = conversationID
        return false
    }

    func markInitialSyncCompleted(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func clearInitialSyncState(for conversationID: UUID) async throws {
        _ = conversationID
    }
}

private actor RecordingHistorySyncStateClient: HistorySyncStateClientType {
    private var cursor: HistorySyncCursor = HistorySyncCursor()
    private var saved: [HistorySyncCursor] = []

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return cursor
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        _ = conversationID
        self.cursor = cursor
        saved.append(cursor)
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {
        cursor = HistorySyncCursor()
        saved.removeAll()
    }

    func hasCompletedInitialSync(for conversationID: UUID) async -> Bool {
        _ = conversationID
        return false
    }

    func markInitialSyncCompleted(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func clearInitialSyncState(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func savedCursors() -> [HistorySyncCursor] {
        saved
    }
}
