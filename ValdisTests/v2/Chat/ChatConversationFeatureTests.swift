import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
    func testConnectedEventClearsLoadingAndRequestsSync() async {
        let conversationID = UUID()

        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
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
            $0.chat = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(.sessionEvent(.connected)) { state in
            state.isSessionConnected = true
            state.mode = .idle
            state.hasRequestedPrimarySync = true
            state.connectionState = .connected
        }

        await store.receive(.delegate(.requestPrimarySync))
        await store.receive(.flushBufferedMessages)

        await store.finish()
    }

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
        let descriptor = ProviderDescriptor(snapshot: provider)
        let error = HandshakeError()

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { _ in throw error },
            handleMessageCreated: { _ in },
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
            submit: { _, _ in },
            cancelActive: { _, _ in },
            registerTerminalEvent: { _ in },
            requiresConnection: { _ in true },
            reset: {}
        )

        let initialState = ChatConversationFeature.State(
            mode: .loading,
            activeConversationId: conversationID,
            activeDescriptor: descriptor,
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
            state.mode = .error(expectedMessage)
            state.connectionState = .failed
        }

        await store.finish()
    }
}
