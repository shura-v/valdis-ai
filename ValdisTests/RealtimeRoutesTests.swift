import XCTest
import Vapor
@testable import Valdis

@MainActor
final class RealtimeRoutesTests: XCTestCase {
    func testHandleProviderResponseCreateDelegatesToLocalFacet() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: messageId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            model: "gemma",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let recorded = await system.facet.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.conversationID, conversationId)
        XCTAssertEqual(recorded.first?.items.first?.id, messageId)
        XCTAssertEqual(recorded.first?.source.connectionId, connectionId)
    }

    func testHandleProviderResponseCreateEmitsErrorOnFacetFailure() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let messageId = UUID()
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            model: "gemma",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.facet.setError(LocalMessageFacetError.serverBackedProvider(kind: .ollama))

        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

    func testHandleProviderResponseCreateDeduplicatesByRequestId() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            model: "gemma",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let recorded = await system.facet.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
    }
}

private struct TestSystem {
    let routes: RealtimeRoutes
    let facet: LocalMessageFacetStub
    let eventEmitter: TestEventEmitter
    let selection: SelectionHarness
}

@MainActor
private func makeSystem() async throws -> TestSystem {
    let storage = try Valdis.Storage.makeInMemoryTestStorage()
    let conversationRepo = storage.conversations
    let messageRepo = storage.messages
    let inferenceStore = InferenceContextStore()
    let socketStore = SocketStore()
    let clientHub = ClientHub()
    let eventEmitter = TestEventEmitter()

    let context = LlmRealtimeContext(
        conversationRepo: conversationRepo,
        messageRepo: messageRepo,
        inferenceStore: inferenceStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )

    let selectionHarness = SelectionHarness()
    let selectionContext = selectionHarness.contextValue()
    let facet = LocalMessageFacetStub()
    let client = await facet.client()

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        selection: selectionContext,
        sessions: .unimplemented,
        localMessageFacet: client
    )

    return TestSystem(
        routes: routes,
        facet: facet,
        eventEmitter: eventEmitter,
        selection: selectionHarness
    )
}

private actor LocalMessageFacetStub {
    private var recorded: [LocalMessageRequest] = []
    private var injectedError: Error?

    func client() -> LocalMessageFacetClient {
        LocalMessageFacetClient(
            submit: { [weak self] request in
                guard let self else { return }
                if let error = await self.injectedError {
                    throw error
                }
                await self.record(request)
            }
        )
    }

    func setError(_ error: Error?) {
        injectedError = error
    }

    func recordedRequests() -> [LocalMessageRequest] {
        recorded
    }

    private func record(_ request: LocalMessageRequest) {
        recorded.append(request)
    }
}

private actor TestEventEmitter: RealtimeEventEmitting {
    private(set) var errors: [String] = []

    func sendMessageIgnored(id _: UUID, connectionId _: UUID) async {}
    func sendMessageCreated(_ dto: MessageDTO, conversationId _: UUID, initiating _: UUID?) async throws {}
    func sendMessageUpdated(_ dto: MessageDTO, conversationId _: UUID, initiating _: UUID?) async throws {}
    func sendConversationStateChanged(_ dto: ConversationDTO, excluding _: UUID?) async {}
    func broadcastToAllConnections(_ event: any RealtimeEvent, excluding _: UUID?) async {}
    func sendError(msg: String, ws _: WebSocket?, connectionId _: UUID?, details _: [String: String]) async {
        errors.append(msg)
    }
}

@MainActor
private final class SelectionHarness {
    private let context = SelectionContext()

    func contextValue() -> SelectionContext {
        context
    }

    func setProvider(kind: ProviderKind) async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: kind,
            label: "Provider",
            baseURL: kind == .ollama ? "http://localhost" : ""
        )
        context.llmProvider = provider
    }
}
