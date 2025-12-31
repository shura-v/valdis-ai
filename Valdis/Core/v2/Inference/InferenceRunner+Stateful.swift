import Foundation
import FoundationModels
import Logging

extension InferenceRunner {
    func runStateful(
        request: InferenceRequest,
        responseId: UUID,
        inferenceId: UUID
    ) async throws -> LlmResponseResult {
        let statefulPrompt = await statefulPromptAssembler.assembleStatefulPrompt(
            for: request,
            mode: request.promptMode,
            inferenceId: inferenceId
        )
        guard let statefulPrompt else {
            throw ProviderError.operationFailed("Missing stateful prompt")
        }

        guard
            await runtimeStore.matches(
                conversationId: request.conversationId,
                inferenceId: inferenceId
            )
        else {
            logger.debug(
                "Skipping stale inference start",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                ]
            )
            throw CancellationError()
        }

        if await shouldProactivelySummarizeStateful(
            statefulPrompt: statefulPrompt,
            request: request
        ) {
            if let proactiveResult = await handleAppleOverflow(
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            ) {
                return proactiveResult
            }
        }

        if let summary = statefulPrompt.summary {
            let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedSummary.isEmpty == false {
                let alreadyPersisted = request.history.contains { snapshot in
                    snapshot.kind == .summaryCheckpoint
                        && snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedSummary
                }
                if alreadyPersisted == false {
                    await persistSummaryCheckpoint(
                        conversationId: request.conversationId,
                        text: trimmedSummary
                    )
                }
            }
        }

        var startMetadata: Logger.Metadata = [
            "conversationId": .string(request.conversationId.uuidString),
            "responseId": .string(responseId.uuidString),
            "model": .string(request.model),
            "hasParams": .stringConvertible(request.params != nil),
            "promptMode": .string(request.promptMode.rawValue),
            "stateful": .stringConvertible(true),
            "sentUserOnly": .stringConvertible(true),
            "userTextLength": .stringConvertible(statefulPrompt.userText.count),
            "hasInstructions": .stringConvertible((statefulPrompt.instructions ?? []).isEmpty == false),
        ]
        if let params = request.params {
            startMetadata.merge(loggerMetadata(for: params)) { current, _ in current }
        }
        logger.debug(
            "Starting inference",
            metadata: startMetadata
        )

        return try await inferenceSessions.withActiveLlmSession(
            capability: .llm
        ) { session in
            if let instructions = statefulPrompt.instructions {
                self.logger.debug(
                    "(Inference) (stateful-init) instructions",
                    metadata: [
                        "instructions": .string(instructions.joined(separator: " | "))
                    ]
                )
                try await session.ensureStatefulSession(
                    conversationID: request.conversationId,
                    instructions: instructions
                )
            }
            self.logger.debug(
                "(Inference) (stateful-turn) user prompt",
                metadata: [
                    "prompt": .string(statefulPrompt.userText)
                ]
            )
            return try await session.sendStatefulTurn(
                conversationID: request.conversationId,
                responseID: responseId,
                userText: statefulPrompt.userText
            )
        }
    }

    func latestUserChunk(from history: [MessageSnapshot]) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return PromptChunk(role: .user, content: trimmed)
    }

    func makeInstructions(
        systemPrompts: [PromptChunk],
        summaryText: String?
    ) -> [String] {
        var prompts = systemPrompts
        if let summaryText, summaryText.isEmpty == false {
            prompts.append(PromptChunk(role: .system, content: summaryText))
            prompts.append(
                PromptChunk(
                    role: .system,
                    content: "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
                )
            )
        }
        return prompts.map(\.content)
    }

    func shouldProactivelySummarizeStateful(
        statefulPrompt: StatefulPrompt,
        request: InferenceRequest
    ) async -> Bool {
        guard request.session.provider?.kind == .apple else { return false }

        let statefulContext: StatefulTranscriptContext
        do {
            statefulContext = try await inferenceSessions.withActiveLlmSession(
                capability: .llm
            ) { session in
                try await session.statefulContext(
                    conversationID: request.conversationId,
                    dropLastUser: false
                )
            }
        } catch {
            return false
        }

        guard let config = promptConfigResolver(request.session.provider, request.params) else {
            return false
        }

        let summarizerSystemPrompts: [PromptChunk]
        if let instructions = statefulContext.instructions {
            summarizerSystemPrompts = instructions.map { PromptChunk(role: .system, content: $0) }
        } else {
            summarizerSystemPrompts = await makeSystemPrompts(
                provider: request.session.provider,
                mode: request.promptMode,
                params: request.params
            ) ?? []
        }

        let estimationHistory = statefulContext.history
        let userChunk = PromptChunk(role: .user, content: statefulPrompt.userText)

        let envelopeTokens = await promptOrchestrator.countTokensForEstimation(
            mode: request.promptMode,
            language: .appPreferred,
            systemPrompts: summarizerSystemPrompts,
            transcriptHistory: estimationHistory,
            trailingPrompt: userChunk,
            config: config
        )

        return envelopeTokens >= ProviderDefaults.LLM.Apple.defaultContextWindowTokens
    }
}
