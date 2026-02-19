import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureErrorTests: XCTestCase {
    func testCapabilityNotConfiguredProducesFriendlyMessage() {
        let message = userFacingErrorMessage(CapabilitySessionRegistryError.capabilityNotConfigured(.llm))
        XCTAssertEqual(message, "Provider error. Your llama is chewing grass — check your provider settings and try again.")
    }

    func testConversationCreationFailedKeepsActiveConversation() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                isSending: true,
                connectionState: .connecting
            )
        ) {
            ChatConversationFeature()
        }

        await store.send(
            ._conversationCreationFailed(
                conversationID,
                "Provider not configured"
            )
        ) {
            $0.isSending = false
            $0.activeConversationId = conversationID
            $0.presentedError = "Provider not configured"
            $0.isSessionConnected = false
            $0.hasRequestedPrimarySync = false
            $0.connectionState = .failed
            $0.isFlushInFlight = false
        }

        await store.finish()
    }

    func testServerBackedMissingBaseURLSurfacesErrorOnSend() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .idle,
            failure: nil
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .unimplemented
            $0.localMessageFacet = .testValue
            $0.chatSettings = .testValue
        }

        await store.send(.sendText("Hello")) {
            $0.sendValidationState = .validating
        }

        let expectedMessage = "Endpoint is not configured. Add a Base URL and try again."

        await store.receive(._sendTextValidationFailed(expectedMessage)) {
            $0.sendValidationState = .rejected
            $0.presentedError = expectedMessage
            $0.isSending = false
        }

        await store.finish()
    }

    func testLocalMissingBaseURLSurfacesErrorOnSend() async {
        let conversationID = UUID()
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Local",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .llm,
            provider: provider,
            phase: .idle,
            failure: nil
        )
        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { provider },
            llmContext: { LlmSelectionContext(selection: nil, provider: provider) }
        )

        let ingestCalled = LockIsolated(false)
        let localFacet = LocalMessageFacetClient(
            ingest: { _ in ingestCalled.setValue(true) },
            startResponse: { _ in },
            submit: { _ in },
            edit: { _ in },
            cancelActiveInference: { _ in },
            regenerateTitle: { _, _ in .started }
        )

        let store = TestStore(
            initialState: ChatConversationFeature.State(

                activeConversationId: conversationID,
                sessionState: sessionState
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = .unimplemented
            $0.localMessageFacet = localFacet
            $0.chatSettings = .testValue
        }

        await store.send(.sendText("Hello")) {
            $0.sendValidationState = .validating
        }

        let expectedMessage = "Endpoint is not configured. Add a Base URL and try again."

        await store.receive(._sendTextValidationFailed(expectedMessage)) {
            $0.sendValidationState = .rejected
            $0.presentedError = expectedMessage
            $0.isSending = false
        }

        await store.finish()

        XCTAssertFalse(ingestCalled.value, "Local facet should not be invoked when endpoint is missing")
    }

    func testHistorySyncFailureSurfacesError() async {
        let conversationID = UUID()
        let error = HistorySyncError(message: "history sync failed")

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                activeConversationId: conversationID,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.chatSelection = .testValue
            $0.chatSettings = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
            $0.historySyncStateClient = HistorySyncStateClientStub()
        }

        await store.send(._historySyncFinished(conversationID, .failed(error))) {
            $0.historyPhase = .failed("history sync failed")
            $0.presentedError = "history sync failed"
            $0.isSending = false
            $0.isFlushInFlight = false
        }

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
