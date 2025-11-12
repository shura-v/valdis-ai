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

    func testHandleConversationItemsCreateStartsResponseWhenEnvelopeProvided() async throws {
        let system = try await makeSystem()
        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "llama",
            params: nil
        )
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            create_response: envelope
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, connectionId: connectionId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.responseID, responseId)
        XCTAssertEqual(started.first?.replyTo, messageId)
        XCTAssertEqual(started.first?.requestID, requestId)
        XCTAssertEqual(started.first?.model, envelope.model)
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

    func testRoutesUseLatestProviderAfterSelectionChange() async throws {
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

        let firstProviderID = UUID()
        await system.selection.setProvider(
            kind: .ollama,
            baseURL: "http://localhost:11434",
            id: firstProviderID
        )
        await system.routes.handleConversationResponseCreate(event, connectionId: connectionId)

        var started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.last?.session?.provider?.id, firstProviderID)
        XCTAssertEqual(started.last?.session?.provider?.baseURL, "http://localhost:11434")

        let secondProviderID = UUID()
        await system.selection.setProvider(
            kind: .ollama,
            baseURL: "http://localhost:11435",
            id: secondProviderID
        )
        let secondEvent = ConversationResponseCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            reply_to: event.reply_to,
            response_id: UUID(),
            model: event.model,
            params: nil
        )
        await system.routes.handleConversationResponseCreate(secondEvent, connectionId: connectionId)

        started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 2)
        XCTAssertEqual(started.last?.session?.provider?.id, secondProviderID)
        XCTAssertEqual(started.last?.session?.provider?.baseURL, "http://localhost:11435")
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

@MainActor
final class RealtimeRoutesIntegrationTests: XCTestCase {
    func testRealtimeInferenceCompletesThroughLocalPipeline() async throws {
        let system = try await makeIntegrationSystem()
        _ = try await system.configureProvider(kind: .ollama)

        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "integration-model",
            params: nil
        )
        let ingestEvent = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello from realtime", id: messageId)],
            create_response: responseEnvelope
        )

        await system.routes.handleConversationItemsCreate(ingestEvent, connectionId: connectionId)

        let snapshots = try await system.waitForAssistantMessage(conversationId: conversationId)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.map(\.role), [.user, .assistant])
        XCTAssertEqual(snapshots.last?.text, "Echo: User: Hello from realtime")

        let recordedRequests = await system.capabilityHandler.requests()
        XCTAssertEqual(recordedRequests.count, 1)
        XCTAssertEqual(recordedRequests.first?.prompt, "User: Hello from realtime")
        XCTAssertEqual(recordedRequests.first?.modelID, responseEnvelope.model)

        let conversation = try await system.storage.conversations.snapshot(conversationId)
        XCTAssertEqual(conversation?.state, .idle)

        let errors = await system.eventEmitter.errors
        XCTAssertTrue(errors.isEmpty)
    }

    func testServerBackedProviderTriggersLegacyGuard() async throws {
        let system = try await makeIntegrationSystem()
        _ = try await system.configureProvider(kind: .serverBacked)

        let connectionId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let ingestEvent = ConversationItemsCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            items: [.init(text: "Should route remotely", id: messageId)],
            create_response: .init(
                response_id: UUID(),
                reply_to: messageId,
                model: "integration-model",
                params: nil
            )
        )

        await system.routes.handleConversationItemsCreate(ingestEvent, connectionId: connectionId)

        let recordedRequests = await system.capabilityHandler.requests()
        XCTAssertTrue(recordedRequests.isEmpty)

        let messages = try await system.storage.messages.orderedMessages(conversationId: conversationId)
        XCTAssertTrue(messages.isEmpty)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors.allSatisfy { $0.contains("server-backed") })
    }

    func testServerBackedBaseURLChangeUpdatesSessionState() async throws {
        let system = try await makeIntegrationSystem()
        let providerID = UUID()

        _ = try await system.configureProvider(
            kind: .serverBacked,
            providerID: providerID,
            baseURL: "https://primary.example"
        )
        var state = await system.stateRegistry.currentState(for: .llm)
        XCTAssertEqual(state.provider?.baseURL, "https://primary.example")

        _ = try await system.configureProvider(
            kind: .serverBacked,
            providerID: providerID,
            baseURL: "https://secondary.example"
        )
        try await system.waitUntilConnected()
        state = await system.stateRegistry.currentState(for: .llm)
        XCTAssertEqual(state.provider?.baseURL, "https://secondary.example")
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
        observeHistory: { _ in AsyncStream { $0.finish() } },
        withLlmSession: { _ in },
        withLlmLease: { body in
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
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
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
    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []

    func sendMessageIgnored(id _: UUID, connectionId _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {
        createdMessages.append(dto)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID,
        initiating _: UUID?
    ) async throws {}

    func sendConversationStateChanged(_ dto: ConversationDTO, excluding _: UUID?) async {
        stateChanges.append(dto)
    }

    func broadcastToAllConnections(_ event: any RealtimeEvent, excluding _: UUID?) async {}

    func sendError(
        msg: String,
        ws _: WebSocket?,
        connectionId _: UUID?,
        details _: [String: String]
    ) async {
        errors.append(msg)
    }

    func messages() -> [MessageDTO] { createdMessages }

    func states() -> [ConversationDTO] { stateChanges }
}

@MainActor
private final class SelectionHarness {
    private var provider: ProviderSnapshot?

    func setProvider(
        kind: ProviderKind,
        baseURL: String? = nil,
        id: UUID = UUID()
    ) async {
        provider = ProviderSnapshot(
            id: id,
            capability: .llm,
            kind: kind,
            label: "Provider",
            baseURL: baseURL ?? defaultBaseURL(for: kind)
        )
    }

    func currentProvider() -> ProviderSnapshot? {
        provider
    }

    private func defaultBaseURL(for kind: ProviderKind) -> String {
        switch kind {
        case .ollama:
            return "http://localhost"
        case .serverBacked:
            return "https://example.invalid"
        case .apple, .whisper:
            return "http://localhost"
        }
    }
}

@MainActor
private func makeIntegrationSystem() async throws -> RealtimeInferenceTestSystem {
    let storage = try Valdis.Storage.makeInMemoryTestStorage()
    let inferenceStore = InferenceContextStore()
    let socketStore = SocketStore()
    let clientHub = ClientHub()
    let eventEmitter = TestEventEmitter()
    let stateRegistry = CapabilitySessionStateRegistry()
    let handler = IntegrationTestLlmCapabilityHandler()
    let providerStore = ProviderSnapshotStore()

    let registry = CapabilitySessionRegistry(
        sessionRegistry: stateRegistry,
        llmFactory: LlmCapabilityFactory { _ in
            (IntegrationTestLlmCapability(handler: handler), nil)
        },
        sttFactory: .unsupported,
        ttsFactory: .unsupported,
        policy: SessionPolicy(),
        providerInstances: .test(store: providerStore),
        storageSelections: .noop,
        observeStorage: false
    )

    let capabilitySessions = CapabilitySessionsClient.live(
        registry: registry,
        stateRegistry: stateRegistry
    )
    let inferenceSessions = InferenceSessionsClient.live(capabilitySessions: capabilitySessions)

    let inferenceRunner = InferenceRunner(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        inferenceStore: inferenceStore,
        eventEmitter: eventEmitter,
        dateProvider: .live,
        idGenerator: .live,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )

    let localFacetActor = LocalMessageFacet(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        inferenceRunner: inferenceRunner,
        eventEmitter: eventEmitter,
        inferenceStore: inferenceStore,
        dateProvider: .live,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )

    let context = LlmRealtimeContext(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        inferenceStore: inferenceStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        localMessageFacet: .live(facet: localFacetActor)
    )

    return RealtimeInferenceTestSystem(
        storage: storage,
        routes: routes,
        registry: registry,
        stateRegistry: stateRegistry,
        eventEmitter: eventEmitter,
        capabilityHandler: handler,
        providerStore: providerStore
    )
}

@MainActor
private struct RealtimeInferenceTestSystem {
    let storage: Valdis.Storage
    let routes: RealtimeRoutes
    let registry: CapabilitySessionRegistry
    let stateRegistry: CapabilitySessionStateRegistry
    let eventEmitter: TestEventEmitter
    let capabilityHandler: IntegrationTestLlmCapabilityHandler
    let providerStore: ProviderSnapshotStore

    func configureProvider(
        kind: ProviderKind,
        providerID: UUID = UUID(),
        baseURL: String? = nil
    ) async throws -> ProviderSnapshot {
        let snapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: kind,
            label: "\(kind.rawValue.capitalized)",
            baseURL: baseURL ?? defaultBaseURL(for: kind)
        )
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        try await waitUntilConnected()
        return snapshot
    }

    func waitUntilConnected(timeout seconds: Double = 2) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(seconds)
        while clock.now < deadline {
            let state = await stateRegistry.currentState(for: .llm)
            if state.phase == .connected {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw RealtimeInferenceTestError.timeout("LLM session did not reach connected state")
    }

    func waitForAssistantMessage(conversationId: UUID, timeout seconds: Double = 2) async throws -> [MessageSnapshot] {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(seconds)
        while clock.now < deadline {
            let snapshots = try await storage.messages.orderedMessages(conversationId: conversationId)
            if snapshots.contains(where: { $0.role == MessageRole.assistant }) {
                return snapshots
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw RealtimeInferenceTestError.timeout("Assistant message was not persisted")
    }
}

private func defaultBaseURL(for kind: ProviderKind) -> String {
    switch kind {
    case .serverBacked:
        return "https://example.invalid"
    case .ollama, .apple, .whisper:
        return "http://localhost"
    }
}

private enum RealtimeInferenceTestError: Error {
    case timeout(String)
}

private actor IntegrationTestLlmCapabilityHandler {
    private var recordedRequests: [LlmInferenceRequest] = []
    private var recordedCancellations: [LlmResponseCancellation] = []

    func record(request: LlmInferenceRequest) {
        recordedRequests.append(request)
    }

    func recordCancellation(_ cancellation: LlmResponseCancellation) {
        recordedCancellations.append(cancellation)
    }

    func requests() -> [LlmInferenceRequest] {
        recordedRequests
    }
}

private struct IntegrationTestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    let handler: IntegrationTestLlmCapabilityHandler

    func listModels(_ request: LlmModelListRequest) async throws -> [String] {
        ["integration-model"]
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        await handler.record(request: request)
        let now = Date()
        let dto = MessageDTO(
            id: UUID(),
            conversation_id: request.conversationID,
            seq: 0,
            role: .assistant,
            text: "Echo: \(request.prompt)",
            created_at: now,
            updated_at: now
        )
        let added = ConversationItemAddedEvent(
            conversation_id: request.conversationID,
            message: dto
        )
        let completion = ConversationResponseCompletedEvent(
            conversation_id: request.conversationID,
            response_id: request.responseID,
            updated_at: now
        )
        return .completed(message: added, completion: completion)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await handler.recordCancellation(cancellation)
    }
}
