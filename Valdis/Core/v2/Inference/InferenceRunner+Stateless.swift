import Foundation
import Logging

extension InferenceRunner {
    func runStateless(
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
    ) async throws -> AsyncStream<InferenceEvent> {
        if let proactiveEvents = await handleProactiveSummary(
            statefulPrompt: nil,
            request: request,
            requestId: requestId,
            replyToMessageID: replyToMessageID,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: currentState
        ) {
            return proactiveEvents
        }

        guard let promptEnvelope = await promptContext.makeStatelessPromptEnvelope(
            for: request
        ) else {
            throw AppError(code: .inference(.invalidRequest))
        }

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            logger.debug(
                "Skipping stale inference start",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                ]
            )
            throw CancellationError()
        }

        var startMetadata: Logger.Metadata = [
            "conversationId": .string(request.conversationId.uuidString),
            "responseId": .string(responseId.uuidString),
            "model": .string(request.model),
            "hasParams": .stringConvertible(request.params != nil),
            "promptMode": .string(request.promptMode.rawValue),
        ]
        if let params = request.params {
            startMetadata.merge(loggerMetadata(for: params)) { current, _ in current }
        }
        startMetadata["systemPromptCount"] = .stringConvertible(promptEnvelope.systemPrompts.count)
        startMetadata["historyCount"] = .stringConvertible(promptEnvelope.history.count)
        if let numKeep = promptEnvelope.numKeepTokens {
            startMetadata["numKeepTokens"] = .stringConvertible(numKeep)
        }
        logger.debug(
            "Starting inference",
            metadata: startMetadata
        )

        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: responseId,
            requestID: requestId,
            replyToMessageID: replyToMessageID,
            modelID: request.model,
            params: request.params,
            history: request.history,
            promptEnvelope: promptEnvelope,
            promptMode: request.promptMode,
            languageCode: request.languageCode,
            voiceGenderHint: request.voiceGenderHint,
            tools: request.tools
        )
        return try await inferenceSessions.withActiveLlmSession(
            capability: .llm
        ) { session in
            InferenceRunner.makeToolLoopStream(
                runtimeStore: self.runtimeStore,
                toolExecutor: self.toolExecutor,
                clientToolExecutionBroker: self.clientToolExecutionBroker,
                toolExecutionStatusTracker: self.toolExecutionStatusTracker,
                logger: self.logger,
                now: self.dateProvider.now,
                request: request,
                conversationId: request.conversationId,
                responseId: responseId,
                inferenceId: inferenceId,
                initialStep: {
                    try await session.createResponseEvents(inferenceRequest)
                },
                continueStep: { rounds in
                    try await session.continueResponseEventsAfterToolResults(
                        request: inferenceRequest,
                        promptEnvelope: promptEnvelope,
                        rounds: rounds
                    )
                }
            )
        }
    }

}

extension StatelessPromptContext {
    func makeStatelessPromptEnvelope(
        for request: InferenceRequest,
        newSummary: String? = nil
    ) async -> PromptEnvelope? {
        guard let trailingUser = latestUserChunk(from: request.history) else {
            logger.error(
                "Missing stateless prompt prerequisites",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(request.responseID?.uuidString ?? "")
                ]
            )
            return nil
        }

        let config = promptConfigResolver(request.session.provider, request.params)
            ?? PromptOrchestratorConfig(
                maxPromptTokens: ProviderDefaults.LLM.safeMinimumPromptTokens,
                tokenizer: .noOp
            )
        let baseSystemPrompts = await makeSystemPrompts(
            request: request,
            provider: request.session.provider,
            mode: request.promptMode,
            params: request.params
        ) ?? []

        let summaryText = newSummary ?? latestSummaryCheckpoint(from: request.history)
        let instructions = makeInstructions(
            systemPrompts: baseSystemPrompts,
            summaryText: summaryText
        ).map { PromptChunk(role: .system, content: $0) }

        let tailBudget = max(1, config.maxPromptTokens / 4)
        let trimmingConfig = PromptOrchestratorConfig(
            maxPromptTokens: tailBudget,
            tokenizer: config.tokenizer
        )

        let chatTail = Array(
            request.history
                .filter { $0.kind == .chat }
                .suffix(100)
        )
        // A new checkpoint replaces earlier text, but selected images still need their user messages.
        let contextTail = newSummary == nil ? chatTail : chatTail.filter { !$0.attachmentIDs.isEmpty || $0.id == chatTail.last?.id }
        var historyChunks = promptOrchestrator.makeHistoryChunks(contextTail)
        if let lastUserIndex = historyChunks.lastIndex(where: { $0.role == .user }) {
            historyChunks.remove(at: lastUserIndex)
        }
        let trimmedHistory = await promptOrchestrator.trimHistoryByTokens(
            systemPrompts: instructions,
            history: historyChunks,
            trailingPrompt: trailingUser,
            params: request.params,
            config: trimmingConfig
        )

        return PromptEnvelope(
            mode: request.promptMode,
            language: .appPreferred,
            systemPrompts: instructions,
            history: trimmedHistory,
            numKeepTokens: nil
        )
    }

}
