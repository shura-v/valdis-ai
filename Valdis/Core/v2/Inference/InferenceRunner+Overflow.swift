import Foundation
import Logging

extension InferenceRunner {
    struct AppleOverflowRetryPlan: Sendable {
        let latestUser: PromptChunk
        let instructionsText: [String]
        let transcriptHistory: [PromptChunk]
    }

    func handleAppleOverflowEvents(
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async -> AsyncStream<InferenceEvent>? {
        guard let plan = await prepareAppleOverflowRetryPlan(
            request: request,
            responseId: responseId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        await runtimeStore.clearRuntime(conversationId: request.conversationId)
        await runtimeStore.setActive(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        )

        return try? await inferenceSessions.withActiveLlmSession(
            capability: .llm
        ) { session in
            try await session.ensureStatefulSession(
                conversationID: request.conversationId,
                instructions: plan.instructionsText,
                history: plan.transcriptHistory,
                tools: request.tools
            )
            return InferenceRunner.makeToolLoopStream(
                toolExecutor: self.toolExecutor,
                now: self.dateProvider.now,
                conversationId: request.conversationId,
                responseId: responseId,
                initialStep: {
                    try await session.sendStatefulTurnEvents(
                        conversationID: request.conversationId,
                        responseID: responseId,
                        userText: plan.latestUser.content,
                        params: request.params
                    )
                },
                continueStep: { rounds in
                    try await session.continueStatefulTurnEventsAfterToolResults(
                        conversationID: request.conversationId,
                        responseID: responseId,
                        params: request.params,
                        rounds: rounds
                    )
                }
            )
        }
    }

    func handleAppleOverflow(
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async -> LlmResponseResult? {
        guard let events = await handleAppleOverflowEvents(
            request: request,
            responseId: responseId,
            inferenceId: inferenceId
        ) else {
            return nil
        }
        return await collectTerminalResult(from: events)
    }

    private func prepareAppleOverflowRetryPlan(
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async -> AppleOverflowRetryPlan? {
        guard let provider = request.session.provider else { return nil }
        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        guard let latestUser = latestUserChunk(from: request.history) else {
            logger.error(
                "Overflow retry missing latest user message",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString)
                ]
            )
            return nil
        }

        let userCount = request.history.filter { $0.role == .user }.count
        if userCount <= 1 {
            return nil
        }

        let context: StatefulTranscriptContext
        do {
            context = try await inferenceSessions.withActiveLlmSession(
                capability: .llm
            ) { session in
                try await session.statefulContext(
                    conversationID: request.conversationId,
                    dropLastUser: true
                )
            }
        } catch {
            logger.error(
                "Overflow retry missing stateful context",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString)
                ]
            )
            return nil
        }

        let summarizerSystemPrompts: [PromptChunk]
        if let instructions = context.instructions {
            summarizerSystemPrompts = instructions.map { PromptChunk(role: .system, content: $0) }
        } else {
            summarizerSystemPrompts = await makeSystemPrompts(
                request: request,
                provider: request.session.provider,
                mode: request.promptMode,
                params: request.params
            ) ?? []
        }

        guard let promptEnvelope = await makeSummarizerEnvelope(
            provider: provider,
            systemPrompts: summarizerSystemPrompts,
            historyChunks: context.history,
            mode: request.promptMode,
            params: request.params
        ) else {
            return nil
        }

        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: request.responseID ?? UUID(),
            requestID: request.requestID ?? UUID(),
            replyToMessageID: request.replyToMessageID ?? UUID(),
            modelID: request.model,
            params: request.params,
            history: request.history,
            promptEnvelope: promptEnvelope,
            promptMode: request.promptMode,
            languageCode: request.languageCode,
            voiceGenderHint: request.voiceGenderHint,
            tools: []
        )

        let summaryText: String
        do {
            summaryText = try await inferenceSessions.withActiveLlmSession(
                capability: .llm
            ) { session in
                if let defaultSummarizer = self.defaultSummarizer {
                    do {
                        return try await defaultSummarizer.summarize(
                            request: inferenceRequest,
                            promptEnvelope: promptEnvelope
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        let metadata: Logger.Metadata = [
                            "conversationId": .string(request.conversationId.uuidString),
                            "error": .string(String(describing: error))
                        ]
                        self.logger.error(
                            "Default summarizer failed; falling back to provider",
                            metadata: metadata
                        )
                    }
                }
                return try await session.summarize(
                    request: inferenceRequest,
                    promptEnvelope: promptEnvelope
                )
            }
        } catch {
            logger.error(
                "Overflow retry summary failed",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        guard let baseSystemPrompts = await makeSystemPrompts(
            request: request,
            provider: request.session.provider,
            mode: request.promptMode,
            params: request.params
        ) else {
            logger.error(
                "Overflow retry missing system prompts",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString)
                ]
            )
            return nil
        }

        let trimmedSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSummary.isEmpty == false {
            await persistSummaryCheckpoint(
                conversationId: request.conversationId,
                text: trimmedSummary
            )
        }

        let instructionsText = makeInstructions(
            systemPrompts: baseSystemPrompts,
            summaryText: trimmedSummary.isEmpty ? summaryText : trimmedSummary
        )

        let transcriptHistory = await makeStatefulTranscriptHistory(
            instructions: instructionsText,
            contextHistory: context.history,
            latestUser: latestUser,
            request: request
        )

        return AppleOverflowRetryPlan(
            latestUser: latestUser,
            instructionsText: instructionsText,
            transcriptHistory: transcriptHistory
        )
    }

    private func collectTerminalResult(
        from events: AsyncStream<InferenceEvent>
    ) async -> LlmResponseResult? {
        for await event in events {
            switch event {
            case let .completed(message, completion):
                return .completed(message: message, completion: completion)
            case let .failed(payload):
                return .failed(payload)
            case let .cancelled(payload):
                return .cancelled(payload)
            case .textDelta, .toolCall:
                continue
            }
        }
        return nil
    }

    private func makeStatefulTranscriptHistory(
        instructions: [String],
        contextHistory: [PromptChunk],
        latestUser: PromptChunk,
        request: InferenceRequest
    ) async -> [PromptChunk] {
        guard let config = promptConfigResolver(
            request.session.provider,
            request.params
        ) else {
            return []
        }

        let tailBudget = max(1, config.maxPromptTokens / 4)
        let trimmingConfig = PromptOrchestratorConfig(
            maxPromptTokens: tailBudget,
            tokenizer: config.tokenizer
        )
        let instructionChunks = instructions.map { PromptChunk(role: .system, content: $0) }

        let trimmed = await promptOrchestrator.trimHistoryByTokens(
            systemPrompts: instructionChunks,
            history: contextHistory,
            trailingPrompt: latestUser,
            params: request.params,
            config: trimmingConfig
        )

        if let last = trimmed.last,
           last.role == .user,
           last.content == latestUser.content {
            return Array(trimmed.dropLast())
        }
        return trimmed
    }
}
