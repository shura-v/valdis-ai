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

        await store.receive(._sendTextValidated("Hello")) {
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

        await store.send(._sendTextValidated("Hello")) {
            $0.sendValidationState = .accepted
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
