import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureHistorySyncTests: XCTestCase {
    func testHistorySyncRequestIgnoredForLocalProvider() async {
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

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
        }

        await store.send(.requestHistorySync)
        await store.finish()
    }

    func testHistorySyncRequestStartsForServerProvider() async {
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
                historyPhase: .idle,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
        }

        await store.send(.requestHistorySync) {
            $0.historyPhase = .syncing
        }

        await store.receive(._historySyncFinished(conversationID, .skipped)) {
            $0.historyPhase = .idle
            $0.isSending = false
        }

        await store.finish()
    }

    func testHistorySyncRequestIsDeferredWhileSyncing() async {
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
                historyPhase: .syncing,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
        }

        await store.send(.requestHistorySync) {
            $0.hasPendingHistorySyncRequest = true
        }

        await store.finish()
    }

    func testHistorySyncSuccessRunsDeferredSyncPass() async {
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
                hasPendingHistorySyncRequest: true,
                historyPhase: .syncing,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
        }

        await store.send(ChatConversationFeature.Action._historySyncFinished(conversationID, .success)) {
            $0.hasPendingHistorySyncRequest = false
            $0.historyPhase = .syncing
            $0.isSending = false
        }

        await store.receive(ChatConversationFeature.Action._historySyncFinished(conversationID, .skipped)) {
            $0.historyPhase = .idle
            $0.isFlushInFlight = false
            $0.isSending = false
        }

        await store.finish()
    }

    func testHistorySyncCompletionClearsSendingState() async {
        let conversationID = UUID()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                isSending: true,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
        }

        await store.send(
            ChatConversationFeature.Action._historySyncFinished(
                conversationID,
                .failed(.init(message: "x"))
            )
        ) {
            $0.isSending = false
            $0.historyPhase = .failed("x")
            $0.presentedError = "x"
            $0.isFlushInFlight = false
        }

        await store.send(ChatConversationFeature.Action._historySyncFinished(conversationID, .skipped)) {
            $0.isSending = false
            $0.historyPhase = .idle
            $0.isFlushInFlight = false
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
