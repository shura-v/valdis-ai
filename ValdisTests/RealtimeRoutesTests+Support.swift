import XCTest
import Vapor
@testable import Valdis
struct TestSystem {
    let routes: RealtimeRoutes
    let facet: LocalMessageFacetStub
    let eventEmitter: RealtimeRoutesTestEventEmitter
    let selection: SelectionHarness
    let clientToolExecutionBroker: ClientToolExecutionBroker
}

@MainActor
func makeSystem(
    registryClient: CapabilitySessionRegistryClient? = nil
) async throws -> TestSystem {
    let storage = try Valdis.Storage.makeInMemoryTestStorage()
    let conversationRepo = storage.conversations
    let messageRepo = storage.messages
    let runtimeStore = ConversationRuntimeStore()
    let socketStore = SocketStore()
    let clientHub = ClientHub()
    let eventEmitter = RealtimeRoutesTestEventEmitter()
    let clientToolExecutionBroker = ClientToolExecutionBroker(
        sendRequest: { _, _ in }
    )

    let selectionHarness = SelectionHarness()
    let capabilitySessions = makeCapabilitySessions(selectionHarness: selectionHarness)

    let sessionRegistryClient = registryClient ?? CapabilitySessionRegistryClient(
        events: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        sessionEvents: {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    let context = LlmRealtimeContext(
        conversationRepo: conversationRepo,
        messageRepo: messageRepo,
        runtimeStore: runtimeStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter,
        capabilitySessions: capabilitySessions,
        inferenceSessions: .noop,
        capabilitySessionRegistry: sessionRegistryClient
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )

    let facet = LocalMessageFacetStub()
    let client = await facet.client()
    let conversationsFacet = LocalConversationsFacetStub()
    let conversationsClient = await conversationsFacet.client()

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        localMessageFacet: client,
        localConversationsFacet: conversationsClient,
        clientToolExecutionBroker: clientToolExecutionBroker
    )

    return TestSystem(
        routes: routes,
        facet: facet,
        eventEmitter: eventEmitter,
        selection: selectionHarness,
        clientToolExecutionBroker: clientToolExecutionBroker
    )
}

actor LocalMessageFacetStub {
    private var ingested: [LocalMessageRequest] = []
    private var started: [LocalMessageRequest] = []
    private var injectedError: Error?
    private var regenerateTitleResult: ConversationTitleGenerator.RequestResult = .started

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
            edit: { _ in },
            cancelActiveInference: { _ in },
            regenerateTitle: { [weak self] _, _ in
                guard let self else { return .inFlight }
                return await self.handleRegenerateTitle()
            }
        )
    }

    func setError(_ error: Error?) {
        injectedError = error
    }

    func setRegenerateTitleResult(_ result: ConversationTitleGenerator.RequestResult) {
        regenerateTitleResult = result
    }

    func recordedIngestRequests() -> [LocalMessageRequest] { ingested }

    func recordedStartRequests() -> [LocalMessageRequest] { started }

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

    private func handleRegenerateTitle() -> ConversationTitleGenerator.RequestResult {
        regenerateTitleResult
    }
}

actor LocalConversationsFacetStub {
    func client() -> LocalConversationsFacetClient {
        LocalConversationsFacetClient(
            create: { _, _ in },
            edit: { _, _ in },
            delete: { _ in }
        )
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
                provider: provider,
                phase: .connected,
                failure: nil
            )
        },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        observeHistory: { _ in AsyncStream { $0.finish() } },
        withLlmSession: { body in
            guard let provider = await selectionHarness.currentProvider() else {
                throw AppError.llmProviderUnavailable(capability: .llm)
            }
            let session = LlmSession(
                snapshot: provider,
                capability: TestLlmCapability(models: defaultModels),
                policy: SessionPolicy()
            )
            let state = SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
            try await body(session, state)
        },
        withSttSession: { _ in },
        withTtsSession: { _ in },
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        updateInventory: { _, _ in },
        refreshInventory: { _ in },
        ensurePersistentConnections: { }
    )
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    var models: [String]

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        models.map { LlmModel(id: $0) }
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        throw CancellationError()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
}

actor RealtimeRoutesTestEventEmitter: RealtimeEventEmitting {
    private(set) var errors: [String] = []
    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []
    private var lifecycleEventsStorage: [ProviderModelLifecycleEvent] = []

    func sendMessageIgnored(id _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {
        createdMessages.append(dto)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {}

    func sendConversationStateChanged(_ dto: ConversationDTO) async {
        stateChanges.append(dto)
    }

    func sendConversationDeleted(conversationId _: UUID) async {}

    func broadcastToAllConnections(_ event: any RealtimeEvent) async {
        if let lifecycle = event as? ProviderModelLifecycleEvent {
            lifecycleEventsStorage.append(lifecycle)
        }
    }

    func sendError(
        appError: AppError,
        ws _: WebSocket?,
        conversationId _: UUID?,
        requestId _: String?,
        fallbackDetails _: [String: String]
    ) async {
        errors.append(appError.userFacingMessage)
    }

    func messages() -> [MessageDTO] { createdMessages }

    func states() -> [ConversationDTO] { stateChanges }

    func lifecycleEvents() -> [ProviderModelLifecycleEvent] {
        lifecycleEventsStorage
    }
}

@MainActor
final class SelectionHarness {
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
        case .openAICompatible:
            return ProviderDefaults.LLM.OpenAICompatible.openAIBaseURL
        case .anthropic:
            return ProviderDefaults.LLM.Anthropic.baseURL
        case .serverBacked:
            return "https://example.invalid"
        case .http, .apple, .whisper, .ttsKit:
            return "http://localhost"
        }
    }
}

final class CapabilityRegistryClientHarness: @unchecked Sendable {
    lazy var client: CapabilitySessionRegistryClient = {
        CapabilitySessionRegistryClient(
            events: { [weak self] in
                guard let self else {
                    return AsyncStream { $0.finish() }
                }
                guard self.streamConsumed == false else {
                    return AsyncStream { $0.finish() }
                }
                self.streamConsumed = true
                return self.stream
            },
            sessionEvents: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            }
        )
    }()
    private let stream: AsyncStream<CapabilitySessionRegistryEvent>
    private let continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation
    private var streamConsumed = false

    init() {
        var continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation!
        let stream = AsyncStream<CapabilitySessionRegistryEvent> { continuation = $0 }
        self.stream = stream
        self.continuation = continuation
    }

    func send(_ event: CapabilitySessionRegistryEvent) {
        continuation.yield(event)
    }

    func finish() {
        continuation.finish()
    }
}

@MainActor
func makeIntegrationSystem() async throws -> RealtimeInferenceTestSystem {
    let storage = try Valdis.Storage.makeInMemoryTestStorage()
    let runtimeStore = ConversationRuntimeStore()
    let socketStore = SocketStore()
    let clientHub = ClientHub()
    let eventEmitter = RealtimeRoutesTestEventEmitter()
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
    )

    let capabilitySessions = CapabilitySessionsClient.live(
        registry: registry,
        stateRegistry: stateRegistry
    )
    let inferenceSessions = InferenceSessionsClient.live(capabilitySessions: capabilitySessions)

    let inferenceRunner = InferenceRunner(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        runtimeStore: runtimeStore,
        eventEmitter: eventEmitter,
        idGenerator: .live,
        inferenceSessions: inferenceSessions,
        promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue)
    )

    let localFacetActor = LocalMessageFacet(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        inferenceRunner: inferenceRunner,
        eventEmitter: eventEmitter,
        runtimeStore: runtimeStore,
        dateProvider: .live,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )
    let storageClient = StorageClient.live(storage: storage)
    let conversationsClient = ConversationsClient.live(storageClient: storageClient)
    let messageDeletionClient = MessageDeletionClient.live(
        messages: MessagesClient.live(repo: storage.messages),
        attachments: AttachmentDeletionClient.live(storageAttachments: storageClient.attachments)
    )
    let conversationDeletionClient = ConversationDeletionClient.live(
        conversations: conversationsClient,
        messages: messageDeletionClient
    )
    let localConversationsFacetActor = LocalConversationsFacet(
        conversations: conversationsClient,
        conversationDeletion: conversationDeletionClient,
        eventEmitter: eventEmitter,
        withConversationDeletion: localFacetActor.withConversationDeletion,
        dateProvider: .live
    )

    let registryClient = CapabilitySessionRegistryClient.live(registry: registry)

    let context = LlmRealtimeContext(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        runtimeStore: runtimeStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions,
        capabilitySessionRegistry: registryClient
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )
    let clientToolExecutionBroker = ClientToolExecutionBroker(
        sendRequest: { _, _ in }
    )

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        localMessageFacet: .live(facet: localFacetActor),
        localConversationsFacet: .live(facet: localConversationsFacetActor),
        clientToolExecutionBroker: clientToolExecutionBroker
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
struct RealtimeInferenceTestSystem {
    let storage: Valdis.Storage
    let routes: RealtimeRoutes
    let registry: CapabilitySessionRegistry
    let stateRegistry: CapabilitySessionStateRegistry
    let eventEmitter: RealtimeRoutesTestEventEmitter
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
    case .http, .ollama, .openAICompatible, .anthropic, .apple, .whisper, .ttsKit:
        return "http://localhost"
    }
}

private enum RealtimeInferenceTestError: Error {
    case timeout(String)
}

actor IntegrationTestLlmCapabilityHandler {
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

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        [LlmModel(id: "integration-model")]
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        await handler.record(request: request)
        let now = Date()
        let promptUser = request.promptEnvelope?
            .history
            .reversed()
            .first(where: { $0.role == .user })?
            .content
        let historyUser = request.history.last(where: { $0.role == .user })?.text
        let echoedUser = promptUser ?? historyUser ?? ""
        let dto = MessageDTO(
            id: UUID(),
            conversation_id: request.conversationID,
            seq: 0,
            role: .assistant,
            text: "Echo: \(echoedUser)",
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
        return LlmResponseResult.completed(message: added, completion: completion).stream()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await handler.recordCancellation(cancellation)
    }
}
