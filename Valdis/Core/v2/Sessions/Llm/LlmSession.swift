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

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try await capability.createResponse(request)
    }

    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try await capability.createResponseEvents(request)
    }

    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        guard let continuing = capability as? any ToolLoopContinuingLlmCapability else {
            throw ProviderError.operationFailed("Capability does not support tool loop continuation")
        }
        return try await continuing.continueResponseEventsAfterToolResults(
            request: request,
            promptEnvelope: promptEnvelope,
            rounds: rounds
        )
    }

    func resumeResponse(_ request: LlmResponseResumeRequest) async throws -> LlmResponseResult {
        try await capability.resumeResponse(request)
    }

    func resumeResponseEvents(_ request: LlmResponseResumeRequest) async throws -> AsyncStream<InferenceEvent> {
        let result = try await capability.resumeResponse(request)
        return AsyncStream { continuation in
            continuation.yield(InferenceEvent(result: result))
            continuation.finish()
        }
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        try await capability.cancelResponse(cancellation)
    }

    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        guard let summarizing = capability as? any SummarizingLlmCapability else {
            throw ProviderError.operationFailed("Capability does not support summarize")
        }
        return try await summarizing.summarize(
            request: request,
            promptEnvelope: promptEnvelope
        )
    }

    func modelListError(for requestID: UUID) async -> String? {
        await capability.modelListError(for: requestID)
    }

    func unloadModel(_ modelID: String) async throws {
        try await capability.unloadModel(modelID)
    }

    func ensureStatefulSession(
        conversationID: UUID,
        instructions: [String],
        history: [PromptChunk],
        tools: [ToolDefinitionDTO]
    ) async throws {
        guard let stateful = capability as? any StatefulLlmCapability else {
            throw ProviderError.operationFailed("Capability is not stateful")
        }
        try await stateful.ensureSession(
            conversationID: conversationID,
            instructions: instructions,
            history: history,
            tools: tools
        )
    }

    func sendStatefulTurn(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> LlmResponseResult {
        guard let stateful = capability as? any StatefulLlmCapability else {
            throw ProviderError.operationFailed("Capability is not stateful")
        }
        return try await stateful.sendTurn(
            conversationID: conversationID,
            responseID: responseID,
            userText: userText,
            params: params
        )
    }

    func sendStatefulTurnEvents(
        conversationID: UUID,
        responseID: UUID,
        userText: String,
        params: LLMParams?
    ) async throws -> AsyncStream<InferenceEvent> {
        guard let stateful = capability as? any StatefulLlmCapability else {
            throw ProviderError.operationFailed("Capability is not stateful")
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
            throw ProviderError.operationFailed("Capability does not support tool loop continuation")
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
            throw ProviderError.operationFailed("Capability is not stateful")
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

    func teardown() async {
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
