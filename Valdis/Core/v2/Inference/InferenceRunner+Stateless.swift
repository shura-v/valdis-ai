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
    ) async throws -> LlmResponseResult {
        if let proactiveResult = await handleProactiveSummary(
            statefulPrompt: nil,
            request: request,
            requestId: requestId,
            replyToMessageID: replyToMessageID,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: currentState
        ) {
            return proactiveResult
        }

        guard let promptEnvelope = await makeStatelessPromptEnvelope(
            for: request
        ) else {
            throw ProviderError.operationFailed("Missing stateless prompt")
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
            items: [],
            modelID: request.model,
            params: request.params,
            history: request.history,
            promptEnvelope: promptEnvelope,
            promptMode: request.promptMode
        )
        return try await inferenceSessions.runInference(
            InferenceCommand(sessionState: currentState, request: inferenceRequest)
        )
    }

    private func makeStatelessPromptEnvelope(
        for request: InferenceRequest
    ) async -> PromptEnvelope? {
        guard
            let config = promptConfigResolver(request.session.provider, request.params),
            let baseSystemPrompts = await makeSystemPrompts(
                provider: request.session.provider,
                mode: request.promptMode,
                params: request.params
            ),
            let trailingUser = latestUserChunk(from: request.history)
        else {
            logger.error(
                "Missing stateless prompt prerequisites",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(request.responseID?.uuidString ?? "")
                ]
            )
            return nil
        }

        let summaryText = latestSummaryCheckpoint(from: request.history)
        let instructions = makeInstructions(
            systemPrompts: baseSystemPrompts,
            summaryText: summaryText
        ).map { PromptChunk(role: .system, content: $0) }

        let tailBudget = max(1, config.contextWindowTokens / 4)
        let trimmingConfig = PromptOrchestratorConfig(
            contextWindowTokens: tailBudget,
            tokenizer: config.tokenizer
        )

        var historyChunks = promptOrchestrator.makeHistoryChunks(request.history)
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

    private func latestUserChunk(
        from history: [MessageSnapshot]
    ) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return PromptChunk(role: .user, content: trimmed)
    }

    private func latestSummaryCheckpoint(
        from history: [MessageSnapshot]
    ) -> String? {
        let trimmed = history
            .reversed()
            .first(where: { $0.kind == .summaryCheckpoint })?
            .text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, trimmed.isEmpty == false else { return nil }
        return trimmed
    }
}
