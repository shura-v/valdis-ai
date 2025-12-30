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

        if let summary = statefulPrompt.summary {
            await persistSummaryCheckpoint(
                conversationId: request.conversationId,
                text: summary
            )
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

    func trimmedSummarizerEnvelope(
        conversationId: UUID,
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(provider, params) else {
            #if DEBUG
                preconditionFailure("Missing prompt config for Apple overflow summarizer")
            #else
                return nil
            #endif
        }
        let trailingPrompt = PromptChunk(
            role: .user,
            content: AppleStatefulPromptAssembler.summarizerPrompt
        )
        let trimmedHistory = await promptOrchestrator.trimHistoryByTokens(
            systemPrompts: systemPrompts,
            history: history,
            trailingPrompt: trailingPrompt,
            params: params,
            config: config
        )
        return PromptEnvelope(
            mode: mode,
            language: .appPreferred,
            systemPrompts: systemPrompts,
            history: trimmedHistory,
            numKeepTokens: nil
        )
    }

    func transcript(
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        dropLastHistoryEntry: Bool
    ) -> Transcript? {
        AppleTranscriptUtils().transcript(
            systemPrompts: systemPrompts,
            history: history,
            dropLastHistoryEntry: dropLastHistoryEntry
        )
    }

    func makeSummarizerSession(
        transcript: Transcript
    ) -> LanguageModelSession? {
        guard SystemLanguageModel.default.availability == .available else {
            return nil
        }
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        return session
    }

    func streamTextResponse(
        from session: LanguageModelSession,
        prompt: String
    ) async throws -> String {
        logger.debug(
            "(Inference) (summarize) streamResponse start",
            metadata: [
                "prompt": .string(prompt)
            ]
        )
        let responseStream = session.streamResponse(
            to: prompt,
            options: GenerationOptions()
        )
        var latestContent = ""
        for try await snapshot in responseStream {
            try Task.checkCancellation()
            latestContent = snapshot.content
        }
        guard latestContent.isEmpty == false else {
            throw ProviderError.operationFailed("Response stream returned no content")
        }
        logger.debug(
            "(Inference) (summarize) streamResponse completed",
            metadata: [
                "prompt": .string(prompt),
                "response": .string(latestContent)
            ]
        )
        return latestContent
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
}
