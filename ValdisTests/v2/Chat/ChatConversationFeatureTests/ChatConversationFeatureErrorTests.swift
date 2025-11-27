import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatConversationFeatureErrorTests: XCTestCase {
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
