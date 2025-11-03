import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ChatConversationFeatureTests: XCTestCase {
    func testConversationItemAddedCancelsActiveOnServer() async {
        let conversationID = UUID()
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )

        actor CancellationProbe {
            private(set) var wasCalled = false
            func mark() { wasCalled = true }
            func check() -> Bool { wasCalled }
        }

        actor FacetProbe {
            private let cancellationProbe: CancellationProbe
            init(cancellationProbe: CancellationProbe) {
                self.cancellationProbe = cancellationProbe
            }

            func handle(event: ConversationItemAddedEvent) async {
                let cancelled = await cancellationProbe.check()
                XCTAssertTrue(cancelled)
            }
        }

        let cancellationProbe = CancellationProbe()
        let facetProbe = FacetProbe(cancellationProbe: cancellationProbe)

        let chatClient = ChatClient(
            setConversationDescriptor: { _, _ in },
            submit: { _, _, _ in },
            cancelActive: { _, _ in
                await cancellationProbe.mark()
            },
            cancelAllForConnection: { _ in },
            registerTerminalEvent: { _ in },
            requiresConnection: { _ in true },
            reset: {}
        )

        let serverFacet = ServerBackedMessageFacetClient(
            stage: { _ in },
            submit: { request in
                ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
            },
            handleMessageCreated: { event in
                await facetProbe.handle(event: event)
            },
            handleConversationCreated: { _ in },
            handleConversationUpdated: { _ in },
            handleConversationDeleted: { _ in }
        )

        let selectionClient = ChatSelectionClient(
            llmSelection: { nil },
            llmProvider: { ProviderSnapshot(
                id: descriptor.id,
                capability: .llm,
                kind: .serverBacked,
                label: "Server",
                baseURL: descriptor.baseURL
            ) },
            llmContext: {
                let provider = ProviderSnapshot(
                    id: descriptor.id,
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: descriptor.baseURL
                )
                return LlmSelectionContext(selection: nil, provider: provider)
            }
        )

        let initialState = ChatConversationFeature.State(
            mode: .idle,
            activeConversationId: conversationID,
            activeDescriptor: descriptor,
            bufferedMessages: [:],
            nextBufferedOrder: 0,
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

        let event = ConversationItemAddedEvent(
            conversationID: conversationID,
            messageID: UUID(),
            seq: 1,
            role: .user,
            text: "Hello",
            createdAt: Date(),
            updatedAt: Date(),
            isDeleted: false
        )

        await store.send(.sessionEvent(.conversationItemAdded(event)))

        await store.finish()
    }

    func testHistoryHydrationTransitionsToIdle() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationID,
                historyPhase: .syncing
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.chat = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        await store.send(._historySyncFinished(conversationID, .success)) { state in
            state.mode = .idle
            state.historyPhase = .idle
        }

        await store.finish()
    }

    func testHistoryFailureSetsError() async {
        let conversationID = UUID()
        let store = TestStore(
            initialState: ChatConversationFeature.State(
                mode: .loading,
                activeConversationId: conversationID
            )
        ) {
            ChatConversationFeature()
        } withDependencies: {
            $0.history = .noop
            $0.chatSettings = .testValue
            $0.chatSelection = .testValue
            $0.chat = .testValue
            $0.localMessageFacet = .testValue
            $0.serverBackedMessageFacet = .testValue
        }

        let error = HistorySyncError(message: "history sync failed")

        await store.send(._historySyncFinished(conversationID, .failed(error))) { state in
            state.mode = .error("history sync failed")
            state.historyPhase = .failed("history sync failed")
        }

        await store.finish()
    }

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
            state.historyPhase = .syncing
        }

        await store.receive(.delegate(.requestPrimarySync))
        await store.receive(._historySyncFinished(conversationID, .skipped))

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
            setConversationDescriptor: { _, _ in },
            submit: { _, _, _ in },
            cancelActive: { _, _ in },
            cancelAllForConnection: { _ in },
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
