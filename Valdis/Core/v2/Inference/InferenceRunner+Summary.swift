import Foundation

extension InferenceRunner {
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

    func shouldProactivelySummarizeStateless(
        request: InferenceRequest
    ) async -> Bool {
        guard let baseConfig = promptConfigResolver(
            request.session.provider,
            request.params
        ) else {
            return false
        }
        let estimationConfig = PromptOrchestratorConfig(
            contextWindowTokens: ProviderDefaults.LLM.Apple.defaultContextWindowTokens,
            tokenizer: baseConfig.tokenizer
        )

        let systemPrompts = await makeSystemPrompts(
            provider: request.session.provider,
            mode: request.promptMode,
            params: request.params
        ) ?? []

        var estimationSnapshots = request.history
        var trailingPrompt: PromptChunk?
        if let last = estimationSnapshots.last, last.role == .user {
            trailingPrompt = PromptChunk(role: .user, content: last.text)
            estimationSnapshots.removeLast()
        }

        let tokenCount = await promptOrchestrator.countTokensForEstimation(
            mode: request.promptMode,
            language: .appPreferred,
            systemPrompts: systemPrompts,
            snapshots: estimationSnapshots,
            trailingPrompt: trailingPrompt,
            config: estimationConfig
        )

        return tokenCount >= ProviderDefaults.LLM.Apple.defaultContextWindowTokens
    }

    func handleStatelessProactiveSummary(
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
    ) async -> LlmResponseResult? {
        guard await shouldProactivelySummarizeStateless(request: request) else {
            return nil
        }
        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        guard let latestUser = request.history.last(where: { $0.role == .user }) else {
            logger.error(
                "Stateless proactive summary missing user message",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString)
                ]
            )
            return nil
        }

        let summarizer = overflowSummarizer ?? AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: languageResolver,
            logger: logger
        )

        guard let summaryText = await summarizer.summarizeHistory(
            conversationId: request.conversationId,
            snapshots: request.history,
            mode: request.promptMode,
            params: request.params,
            provider: request.session.provider,
            dropLastHistoryEntry: true
        ) else {
            return nil
        }

        let trimmedSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedSummary.isEmpty == false else {
            return nil
        }

        await persistSummaryCheckpoint(
            conversationId: request.conversationId,
            text: trimmedSummary
        )

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        guard let baseSystemPrompts = await makeSystemPrompts(
            provider: request.session.provider,
            mode: request.promptMode,
            params: request.params
        ) else {
            return nil
        }
        let instructions = makeInstructions(
            systemPrompts: baseSystemPrompts,
            summaryText: trimmedSummary
        )
        let instructionChunks = instructions.map { PromptChunk(role: .system, content: $0) }
        let userChunk = PromptChunk(role: .user, content: latestUser.text)

        let promptEnvelope = PromptEnvelope(
            mode: request.promptMode,
            language: .appPreferred,
            systemPrompts: instructionChunks,
            history: [userChunk],
            numKeepTokens: nil
        )

        let summarySnapshot = MessageSnapshot(
            id: idGenerator.next(),
            conversationId: request.conversationId,
            seq: 0,
            isDeleted: false,
            role: .assistant,
            kind: .summaryCheckpoint,
            origin: .text,
            text: trimmedSummary,
            createdAt: dateProvider.now(),
            updatedAt: dateProvider.now()
        )

        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: responseId,
            requestID: requestId,
            replyToMessageID: replyToMessageID,
            items: [],
            modelID: request.model,
            params: request.params,
            history: [summarySnapshot, latestUser],
            promptEnvelope: promptEnvelope,
            promptMode: request.promptMode
        )

        return try? await inferenceSessions.runInference(
            InferenceCommand(sessionState: currentState, request: inferenceRequest)
        )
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

    func persistSummaryCheckpoint(
        conversationId: UUID,
        text: String
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return }

        let timestamp = dateProvider.now()
        let snapshot = MessageSnapshot(
            id: idGenerator.next(),
            conversationId: conversationId,
            seq: 0,
            isDeleted: false,
            role: .assistant,
            kind: .summaryCheckpoint,
            origin: .text,
            text: trimmed,
            createdAt: timestamp,
            updatedAt: timestamp
        )

        do {
            try await messageRepo.upsert(snapshot)
            try await conversationRepo.markActivity(
                conversationId: conversationId,
                at: timestamp
            )
        } catch {
            logger.error(
                "Failed to persist summary checkpoint",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "messageId": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return
        }

        do {
            try await eventEmitter.sendMessageCreated(
                MessageDTO(snapshot: snapshot),
                conversationId: conversationId
            )
        } catch {
            logger.error(
                "Failed to emit summary checkpoint",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "messageId": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
