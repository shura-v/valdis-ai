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

    func testServerBackedSubmitFailureSurfacesError() async {
        struct HandshakeError: Error, CustomStringConvertible {
            var description: String { "Handshake failed" }
        }

        let conversationID = UUID()
        let messageID = UUID()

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
            edit: { _ in },
            resumeResponse: { _ in },
            cancelActiveInference: { _ in },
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

        let tempMessage = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .user,
            text: "Hello",
            createdAt: Date(),
            updatedAt: Date()
        )

        let tempHistory = StorageTempHistoryClient(
            createConversation: { _ in },
            createMessage: { _ in },
            promoteConversation: { _, _ in },
            promoteMessage: { _, _ in MessagePromotionResult(promotedMessageIDs: [], cursor: MessagePromotionCursor(), didAdvanceCursor: false) },
            hasPendingMessages: { _ in true },
            pendingMessages: { _ in [tempMessage] },
            markMessagesAcknowledged: { _ in },
            deleteConversation: { _ in },
            deleteMessage: { _ in },
            conversationSnapshot: { _ in nil }
        )

        let storageClient = StorageClient(
            selections: .unimplemented,
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: tempHistory,
            lastResource: .unimplemented
        )

        let initialState = ChatConversationFeature.State(

            activeConversationId: conversationID,
            isSessionConnected: true,
            hasRequestedPrimarySync: true,
            isFlushInFlight: false
        )

        let store = TestStore(initialState: initialState) {
            ChatConversationFeature()
        } withDependencies: {
            $0.conversations = .testValue
            $0.chatSettings = .testValue
            $0.capabilitySessions = .noop
            $0.chatSelection = selectionClient
            $0.serverBackedMessageFacet = serverFacet
            $0.localMessageFacet = .testValue
            $0.storageClient = storageClient
        }

        await store.send(.flushBufferedMessages) { state in
            state.isFlushInFlight = true
        }

        let rawMessage = String(describing: error)
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedMessage = trimmed.hasSuffix(".") ? trimmed : trimmed + "."

        await store.receive(
            ._flushPrepared(
                conversationID,
                [ConversationItemsCreateEvent.Item(text: "Hello", id: messageID)]
            )
        )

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
