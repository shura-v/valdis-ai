import Foundation
import Logging

actor LlmSession {
    private let snapshot: ProviderSnapshot
    private let capability: LlmCapability
    private let policy: SessionPolicy
    private let conversationAuthority: ConversationAuthority
    private let conversationsFacet: LlmConversationsFacet?
    private let conversationQueue: ConversationOperationQueue?
    private let sharedTransport: (any TransportConnection)?
    private struct HttpTurn {
        enum Phase { case running, superseded, publishing }
        let conversationID: UUID
        let responseID: UUID
        let task: Task<Void, Never>
        var phase = Phase.running
    }
    private var httpTurns: [UUID: HttpTurn] = [:]
    private var isTornDown = false

    init(
        snapshot: ProviderSnapshot,
        capability: LlmCapability,
        policy: SessionPolicy,
        sharedTransport: (any TransportConnection)? = nil,
        clock: some Clock<Duration> = ContinuousClock(),
        logger: Logger = Logger(label: "Sessions.LlmSession")
    ) {
        self.snapshot = snapshot
        self.capability = capability
        self.policy = policy
        self.sharedTransport = sharedTransport

        let authority = snapshot.conversationAuthority
        conversationAuthority = authority

        if authority.requiresQueueing {
            if let facet = capability.conversationsFacet {
                conversationsFacet = facet
                conversationQueue = ConversationOperationQueue(
                    retryPolicy: policy.retryPolicy,
                    clock: clock,
                    logger: logger
                )
            } else {
                conversationsFacet = nil
                conversationQueue = nil
                logger.warning(
                    "Server-backed provider missing conversations facet",
                    metadata: [
                        "providerKind": .string(snapshot.kind.rawValue),
                        "baseURL": .string(snapshot.baseURL)
                    ]
                )
            }
        } else {
            conversationsFacet = capability.conversationsFacet
            conversationQueue = nil
        }
    }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await capability.listModels(request)
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        guard capability is HttpLlmCapability else { return try await capability.createResponseEvents(request) }
        let (stream, events) = AsyncStream<InferenceEvent>.makeStream()
        defer { events.finish() }
        try await runHttpTurn(conversationID: request.conversationID, responseID: request.responseID) { http, _ in
            try await http.complete(request, executeTool: nil)
        } finish: { event in
            if let event { events.yield(event) }
        }
        return stream
    }

    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        guard let continuing = capability as? any ToolLoopContinuingLlmCapability else {
            throw AppError(code: .inference(.toolLoopContinuationUnavailable))
        }
        return try await continuing.continueResponseEventsAfterToolResults(
            request: request,
            promptEnvelope: promptEnvelope,
            rounds: rounds
        )
    }

    func resumeResponseEvents(_ request: LlmResponseResumeRequest) async throws -> AsyncStream<InferenceEvent> {
        try await capability.resumeResponseEvents(request)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation, waitForPublication: Bool = false) async throws {
        if capability is HttpLlmCapability {
            for turn in httpTurns.values where turn.conversationID == cancellation.conversationID && turn.responseID == cancellation.responseID && turn.phase == .running {
                turn.task.cancel()
            }
            // A queued replacement may already own the response ID while its predecessor is still publishing.
            if waitForPublication, let publication = httpTurns.values.first(where: {
                $0.conversationID == cancellation.conversationID && $0.phase == .publishing
            })?.task {
                await publication.value
            }
        } else {
            try await capability.cancelResponse(cancellation)
        }
    }

    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        guard let summarizing = capability as? any SummarizingLlmCapability else {
            throw AppError(code: .inference(.summaryUnavailable))
        }
        return try await summarizing.summarize(
            request: request,
            promptEnvelope: promptEnvelope
        )
    }

    func unloadModel(_ modelID: String) async throws {
        try await capability.unloadModel(modelID)
    }

    func ensureStatefulSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO],
        clientTools: [ToolDefinitionDTO]
    ) async throws {
        guard let stateful = capability as? any StatefulLlmCapability else {
            throw AppError(code: .inference(.statefulCapabilityUnavailable))
        }
        try await stateful.ensureSession(
            conversationID: conversationID,
            instructions: instructions,
            history: history,
            tools: tools,
            clientTools: clientTools
        )
    }

    func sendStatefulTurnEvents(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> AsyncStream<InferenceEvent> {
        guard let stateful = capability as? any StatefulLlmCapability else {
            throw AppError(code: .inference(.statefulCapabilityUnavailable))
        }
        return try await stateful.sendTurnEvents(
            conversationID: conversationID,
            responseID: responseID,
            userText: userText,
            params: params
        )
    }

    func continueStatefulTurnEventsAfterToolResults(
        conversationID: UUID,
        responseID: UUID,
        params: LLMParams?,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        guard let continuing = capability as? any StatefulToolLoopContinuingLlmCapability else {
            throw AppError(code: .inference(.toolLoopContinuationUnavailable))
        }
        return try await continuing.continueTurnEventsAfterToolResults(
            conversationID: conversationID,
            responseID: responseID,
            params: params,
            rounds: rounds
        )
    }

    func statefulContext(
        conversationID: UUID,
        dropLastUser: Bool
    ) async throws -> StatefulTranscriptContext {
        guard let stateful = capability as? any StatefulLlmCapability else {
            throw AppError(code: .inference(.statefulCapabilityUnavailable))
        }
        return try await stateful.statefulContext(conversationID: conversationID, dropLastUser: dropLastUser)
    }

    func enqueueConversationOperation(_ operation: ConversationOp) async {
        guard conversationAuthority.requiresQueueing,
              let queue = conversationQueue else { return }
        await queue.enqueue(operation)
    }

    func pendingConversationOperations() async -> [ConversationOp] {
        guard let queue = conversationQueue else { return [] }
        return await queue.snapshot()
    }

    @discardableResult
    func performServerBackedLifecycle(
        attach: @escaping @Sendable () async throws -> Void,
        hydrate: @escaping @Sendable () async throws -> Void
    ) async throws -> ConversationQueueFlushResult? {
        let attachClosure = attach
        let hydrateClosure = hydrate
        try await attachClosure()
        try await hydrateClosure()

        guard conversationAuthority.requiresQueueing,
              let queue = conversationQueue,
              let facet = conversationsFacet else {
            return nil
        }

        let result = try await queue.flush(using: facet)
        return result
    }

    func discardHttpTurns(for conversationID: UUID) async {
        let turns = httpTurns.filter { $0.value.conversationID == conversationID }
        for (id, turn) in turns where turn.phase != .publishing {
            httpTurns[id]?.phase = .superseded
            turn.task.cancel()
        }
        // A committed publication must finish before its persisted messages are deleted.
        for turn in turns.values { await turn.task.value }
    }

    func teardown() async {
        isTornDown = true
        let turns = Array(httpTurns.values)
        for turn in turns where turn.phase != .publishing { turn.task.cancel() }
        for turn in turns { await turn.task.value }
        if let transport = sharedTransport {
            await transport.shutdown()
        }
    }

    func transportConnection() -> (any TransportConnection)? {
        sharedTransport
    }

    func currentConversationsFacet() -> LlmConversationsFacet? {
        conversationsFacet
    }
}

extension LlmSession: LlmSummarizer {}

extension LlmSession {
    /// Revoke only the observed predecessor on admission; its committed publication remains a barrier.
    func supersedeHttpTurns(for conversationID: UUID, responseID: UUID? = nil) -> Task<Void, Never>? {
        var publication: Task<Void, Never>?
        for (id, turn) in httpTurns where turn.conversationID == conversationID {
            switch turn.phase {
            case .running where responseID == nil || responseID == turn.responseID:
                httpTurns[id]?.phase = .superseded
                turn.task.cancel()
            case .publishing: publication = turn.task
            default: break
            }
        }
        return publication
    }

    func runHttpTurn(
        conversationID: UUID, responseID: UUID, now: @escaping @Sendable () -> Date = { Date() },
        generate: @escaping @Sendable (HttpLlmCapability, UUID) async throws -> InferenceEvent,
        finish: @escaping @Sendable (InferenceEvent?) async -> Void
    ) async throws {
        guard !isTornDown else { throw CancellationError() }
        guard let http = capability as? HttpLlmCapability else { throw AppError(code: .provider(.capabilityUnavailable)) }
        let inferenceID = UUID()
        let publication = supersedeHttpTurns(for: conversationID)
        let task = Task<Void, Never> { () async -> Void in
            defer { httpTurns[inferenceID] = nil }
            // Once a terminal event is committed, finish publishing it before the next turn enters streaming.
            await publication?.value
            guard let turn = httpTurns[inferenceID], turn.phase == .running else { return }
            let store = http.runtimeStore
            await store.setActive(conversationId: conversationID, inferenceId: inferenceID, responseID: responseID, task: turn.task)
            func cancelled() -> InferenceEvent {
                .cancelled(.init(conversationID: conversationID, responseID: responseID, updatedAt: now()))
            }
            let terminal: InferenceEvent
            do {
                try Task.checkCancellation()
                terminal = try await generate(http, inferenceID)
            } catch {
                let error = AppError.from(error)
                if Task.isCancelled || error.code == .inference(.cancelled) {
                    terminal = cancelled()
                } else {
                    var details = error.details?.entries ?? [:]
                    details["app_error_code"] = error.code.stableCode
                    terminal = .failed(.init(conversationID: conversationID, responseID: responseID, error: .init(message: error.userFacingMessage, details: details), updatedAt: now()))
                }
            }
            if await store.matches(conversationId: conversationID, inferenceId: inferenceID), httpTurns[inferenceID]?.phase == .running {
                httpTurns[inferenceID]?.phase = .publishing
                await finish(Task.isCancelled ? cancelled() : terminal)
            } else {
                await finish(nil)
            }
            await store.clear(conversationId: conversationID, inferenceId: inferenceID)
        }
        httpTurns[inferenceID] = HttpTurn(conversationID: conversationID, responseID: responseID, task: task)
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}
