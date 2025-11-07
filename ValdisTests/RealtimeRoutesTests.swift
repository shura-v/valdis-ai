import XCTest
import Vapor
@testable import Valdis

@MainActor
final class RealtimeRoutesTests: XCTestCase {
    func testHandleConversationItemsCreateDelegatesToLocalFacetIngest() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: messageId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let recorded = await system.facet.recordedIngestRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.conversationID, conversationId)
        XCTAssertEqual(recorded.first?.items.first?.id, messageId)
        XCTAssertEqual(recorded.first?.source.connectionId, connectionId)
    }

    func testHandleConversationItemsCreateEmitsErrorOnFacetFailure() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let messageId = UUID()
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.selection.setProvider(kind: .ollama)
        await system.facet.setError(LocalMessageFacetError.serverBackedProvider(kind: .ollama))

        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

    func testHandleConversationItemsCreateDeduplicatesByRequestId() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let recorded = await system.facet.recordedIngestRequests()
        XCTAssertEqual(recorded.count, 1)
    }

    func testHandleConversationResponseCreateDelegatesToLocalFacetStart() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: LLMParams(maxContextMessages: 16)
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.conversationID, conversationId)
        XCTAssertEqual(started.first?.model, event.model)
        XCTAssertEqual(started.first?.responseID, responseId)
        XCTAssertEqual(started.first?.source.connectionId, connectionId)
        XCTAssertEqual(started.first?.replyTo, event.reply_to)
    }

    func testHandleConversationResponseCreateAttachesSessionState() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        await system.selection.setProvider(kind: .ollama)
        let provider = system.selection.currentProvider()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.session?.provider?.id, provider?.id)
        XCTAssertEqual(started.first?.session?.phase, .connected)
    }

    func testHandleConversationResponseCreateEmitsErrorOnFacetFailure() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.facet.setError(LocalMessageFacetError.missingModel)

        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

    func testHandleConversationResponseCreateDeduplicatesByRequestId() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: UUID(),
            model: "llama",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)
        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
    }

    func testHandleConversationResponseCreateRecoversAfterProviderReconnect() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        var errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        var started = await system.facet.recordedStartRequests()
        XCTAssertTrue(started.isEmpty)

        await system.selection.setProvider(kind: .ollama)

        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.conversationID, conversationId)
        XCTAssertEqual(started.first?.responseID, responseId)
    }

    func testHandleConversationItemsCreateAttachesSessionState() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()

        await system.selection.setProvider(kind: .ollama)
        let provider = system.selection.currentProvider()

        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let ingested = await system.facet.recordedIngestRequests()
        XCTAssertEqual(ingested.count, 1)
        XCTAssertEqual(ingested.first?.session?.provider?.id, provider?.id)
    }

    func testHandleConversationItemsCreateEmitsErrorWhenSessionUnavailable() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let ingested = await system.facet.recordedIngestRequests()
        XCTAssertEqual(ingested.count, 0)
        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

    func testBeforeDisconnectCancelsLocalFacet() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()

        await system.routes.notifyBeforeDisconnect(connectionId: connectionId)

        let cancellations = await system.facet.recordedCancellationConnections()
        XCTAssertEqual(cancellations, [connectionId])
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

    let selectionHarness = SelectionHarness()
    let capabilitySessions = makeCapabilitySessions(selectionHarness: selectionHarness)

    let context = LlmRealtimeContext(
        conversationRepo: conversationRepo,
        messageRepo: messageRepo,
        inferenceStore: inferenceStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter,
        capabilitySessions: capabilitySessions,
        inferenceSessions: .noop
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )

    let facet = LocalMessageFacetStub()
    let client = await facet.client()

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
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
    private var ingested: [LocalMessageRequest] = []
    private var started: [LocalMessageRequest] = []
    private var injectedError: Error?
    private var cancelledConnections: [UUID] = []

    func client() -> LocalMessageFacetClient {
        LocalMessageFacetClient(
            ingest: { [weak self] request in
                guard let self else { return }
                try await self.handleIngest(request)
            },
            startResponse: { [weak self] request in
                guard let self else { return }
                try await self.handleStart(request)
            },
            submit: { [weak self] request in
                guard let self else { return }
                try await self.handleSubmit(request)
            },
            cancelActiveForConnection: { [weak self] connectionId in
                guard let self else { return }
                await self.recordCancellation(connectionId)
            }
        )
    }

    func setError(_ error: Error?) {
        injectedError = error
    }

    func recordedIngestRequests() -> [LocalMessageRequest] { ingested }

    func recordedStartRequests() -> [LocalMessageRequest] { started }

    func recordedCancellationConnections() -> [UUID] { cancelledConnections }

    private func recordIngest(_ request: LocalMessageRequest) {
        ingested.append(request)
    }

    private func recordStart(_ request: LocalMessageRequest) {
        started.append(request)
    }

    private func handleIngest(_ request: LocalMessageRequest) async throws {
        if let error = injectedError {
            throw error
        }
        recordIngest(request)
    }

    private func handleStart(_ request: LocalMessageRequest) async throws {
        if let error = injectedError {
            throw error
        }
        recordStart(request)
    }

    private func handleSubmit(_ request: LocalMessageRequest) async throws {
        try await handleIngest(request)
        try await handleStart(request)
    }

    private func recordCancellation(_ connectionId: UUID) {
        cancelledConnections.append(connectionId)
    }
}

@MainActor
private func makeCapabilitySessions(selectionHarness: SelectionHarness) -> CapabilitySessionsClient {
    let defaultModels = ["test-model"]

    return CapabilitySessionsClient(
        current: { capability in
            guard capability == .llm else { return nil }
            guard let provider = await selectionHarness.currentProvider() else { return nil }
            return SessionState(
                capability: .llm,
                connectionId: UUID(),
                provider: provider,
                phase: .connected,
                lastTransitionAt: Date(),
                failure: nil
            )
        },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        withLlmSession: { _, _ in },
        withLlmLease: { _, body in
            guard let provider = await selectionHarness.currentProvider() else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
            }
            let session = LlmSession(
                snapshot: provider,
                capability: TestLlmCapability(models: defaultModels),
                policy: SessionPolicy()
            )
            let state = SessionState(
                capability: .llm,
                connectionId: UUID(),
                provider: provider,
                phase: .connected,
                lastTransitionAt: Date(),
                failure: nil
            )
            let lease = SessionLease(
                session: session,
                state: state,
                token: SessionLeaseToken(capability: .llm, connectionId: nil)
            )
            try await body(lease)
        },
        withSttSession: { _, _ in },
        withTtsSession: { _, _ in },
        withHistorySession: { _, _ in },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
        reset: { _ in }
    )
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    var models: [String]

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        models
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        throw CancellationError()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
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

    func currentProvider() -> ProviderSnapshot? {
        context.llmProvider
    }
}
