import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureHistoryTests: XCTestCase {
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
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.presentedError = nil
            state.historyPhase = .idle
            state.isSending = false
        }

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
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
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

    func testHistoryFailureDoesNotTriggerServerResponseFallback() async {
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
        let submitExpectation = expectation(description: "submit should not be called")
        submitExpectation.isInverted = true
        let resumeExpectation = expectation(description: "resume should not be called")
        resumeExpectation.isInverted = true

        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submitItemsCreate: { request in
                submitExpectation.fulfill()
                return ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            edit: { _ in },
            resumeResponse: { _ in
                resumeExpectation.fulfill()
            },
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
                shouldCreateServerResponseAfterHistorySync: true,
                historyPhase: .syncing,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.historySyncStateClient = HistorySyncStateClientStub()
            $0.chatSettings = .testValue
            $0.chatSelection = selectionClient
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = serverFacet
            $0.messages = .testValue
            $0.conversations = .testValue
        }

        await store.send(._historySyncFinished(conversationID, .failed(.init(message: "history sync failed")))) {
            $0.isSending = false
            $0.shouldCreateServerResponseAfterHistorySync = false
            $0.presentedError = "history sync failed"
            $0.historyPhase = .failed("history sync failed")
            $0.isFlushInFlight = false
        }

        await fulfillment(of: [submitExpectation, resumeExpectation], timeout: 0.2)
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
            $0.serverBackedMessageFacet = .testValue
            $0.localMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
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

private struct HistorySyncStateClientStub: HistorySyncStateClientType {
    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return HistorySyncCursor()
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
