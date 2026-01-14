import Foundation
import FoundationModels
import Logging

extension InferenceRunner {
    func handleProactiveSummary(
        statefulPrompt: StatefulPrompt?,
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
    ) async -> LlmResponseResult? {
        guard let provider = request.session.provider else { return nil }

        switch provider.kind {
        case .apple:
            guard let statefulPrompt else { return nil }
            guard await shouldProactivelySummarizeStateful(
                statefulPrompt: statefulPrompt,
                request: request
            ) else { return nil }
            return await handleStatefulProactiveSummary(
                statefulPrompt,
                request: request,
                requestId: requestId,
                replyToMessageID: replyToMessageID,
                responseId: responseId,
                inferenceId: inferenceId,
                currentState: currentState
            )
        case .ollama, .openAICompatible, .anthropic:
            guard await shouldProactivelySummarizeStateless(request: request) else {
                return nil
            }
            return await handleStatelessProactiveSummary(
                request: request,
                requestId: requestId,
                replyToMessageID: replyToMessageID,
                responseId: responseId,
                inferenceId: inferenceId,
                currentState: currentState
            )
        case .serverBacked, .whisper:
            logger.error(
                "Unsupported provider for proactive summary",
                metadata: [
                    "providerKind": .string(provider.kind.rawValue),
                    "conversationId": .string(request.conversationId.uuidString)
                ]
            )
            return nil
        }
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

        return envelopeTokens >= ProviderDefaults.LLM.safeMinimumPromptTokens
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

        if let summaryDecision = await shouldSummarizeConsideringExistingSummary(
            request: request,
            baseConfig: baseConfig
        ) {
            return summaryDecision
        }

        let estimationConfig = PromptOrchestratorConfig(
            maxPromptTokens: ProviderDefaults.LLM.safeMinimumPromptTokens,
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

        return tokenCount >= ProviderDefaults.LLM.safeMinimumPromptTokens
    }

    private func shouldSummarizeConsideringExistingSummary(
        request: InferenceRequest,
        baseConfig: PromptOrchestratorConfig
    ) async -> Bool? {
        guard
            let summaryEntry = request.history.enumerated().reversed()
                .first(where: { $0.element.kind == .summaryCheckpoint }),
            summaryEntry.element.text.isEmpty == false,
            let trailingUserChunk = latestUserChunk(from: request.history)
        else {
            return nil
        }
        let summaryText = summaryEntry.element.text

        let baseSystemPrompts = await makeSystemPrompts(
            provider: request.session.provider,
            mode: request.promptMode,
            params: request.params
        ) ?? []
        guard baseSystemPrompts.isEmpty == false else { return nil }
        let instructions = makeInstructions(
            systemPrompts: baseSystemPrompts,
            summaryText: summaryText
        )
        let instructionChunks = instructions.map { PromptChunk(role: .system, content: $0) }

        let chatEntries = request.history
            .enumerated()
            .filter { $0.element.kind == .chat }
        var tailEntries = Array(chatEntries.suffix(100))

        if let trailingUserId = request.history.last(where: { $0.role == .user })?.id,
           let trailingIndex = tailEntries.lastIndex(where: { $0.element.id == trailingUserId }) {
            tailEntries.remove(at: trailingIndex)
        }

        guard let firstAfterSummary = tailEntries.first(where: { $0.offset > summaryEntry.offset }) else {
            return false
        }

        var entries: [(offset: Int, snapshot: MessageSnapshot, chunk: PromptChunk)] = []
        entries.reserveCapacity(tailEntries.count)
        for entry in tailEntries {
            let trimmed = entry.element.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { continue }
            let chunk: PromptChunk
            switch entry.element.role {
            case .user:
                chunk = PromptChunk(role: .user, content: trimmed)
            case .assistant:
                chunk = PromptChunk(role: .assistant, content: trimmed)
            }
            entries.append((entry.offset, entry.element, chunk))
        }

        guard entries.isEmpty == false else { return false }

        let tailBudget = max(1, baseConfig.maxPromptTokens / 4)
        let trimmingConfig = PromptOrchestratorConfig(
            maxPromptTokens: tailBudget,
            tokenizer: baseConfig.tokenizer
        )

        let trimmedHistory = await promptOrchestrator.trimHistoryByTokens(
            systemPrompts: instructionChunks,
            history: entries.map(\.chunk),
            trailingPrompt: trailingUserChunk,
            params: request.params,
            config: trimmingConfig
        )

        guard trimmedHistory.isEmpty == false else { return true }

        let trimmedCount = max(0, trimmedHistory.count - 1) // drop trailing user
        let trimmedIds = entries.suffix(trimmedCount).map(\.snapshot.id)

        if trimmedIds.contains(firstAfterSummary.element.id) == false {
            return true
        }

        logger.info(
            "Skipping proactive summary; existing summary still within prompt window",
            metadata: [
                "conversationId": .string(request.conversationId.uuidString),
                "summaryId": .string(summaryEntry.element.id.uuidString),
                "firstAfterSummaryId": .string(firstAfterSummary.element.id.uuidString)
            ]
        )
        return false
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

        guard let summaryText = await summarizeSnapshotsWithProviderChoice(
            request: request,
            dropLastHistoryEntry: true,
            inferenceId: inferenceId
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

    func handleStatefulProactiveSummary(
        _ statefulPrompt: StatefulPrompt,
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
    ) async -> LlmResponseResult? {
        guard let provider = request.session.provider else {
            return nil
        }
        switch provider.kind {
        case .apple:
            return await handleAppleOverflow(
                request: request,
                responseId: responseId,
                inferenceId: inferenceId
            )
        case .ollama, .openAICompatible, .anthropic:
            return await handleStatelessProactiveSummary(
                request: request,
                requestId: requestId,
                replyToMessageID: replyToMessageID,
                responseId: responseId,
                inferenceId: inferenceId,
                currentState: currentState
            )
        case .serverBacked, .whisper:
            logger.error(
                "Unsupported provider for proactive summary",
                metadata: [
                    "providerKind": .string(provider.kind.rawValue),
                    "conversationId": .string(request.conversationId.uuidString)
                ]
            )
            return nil
        }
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

    private func summarizeSnapshotsWithProviderChoice(
        request: InferenceRequest,
        dropLastHistoryEntry: Bool,
        inferenceId: UUID? = nil
    ) async -> String? {
        guard let provider = request.session.provider else { return nil }
        let appleTokenizerOverride = appleTokenizer(params: request.params)
        var appleSummary: String?
        let shouldUseAppleSummarizer = useAppleSummarizer && appleSummarizationAvailable()
        if shouldUseAppleSummarizer {
            if let envelopeParts = await makeSummarizerEnvelope(
                request: request,
                provider: provider,
                dropLastHistoryEntry: dropLastHistoryEntry,
                tokenizerOverride: appleTokenizerOverride
            ) {
                let (appleEnvelope, appleSnapshots) = envelopeParts
                if provider.kind == .apple {
                    return await summarizeWithProviderSession(
                        request: request,
                        provider: provider,
                        envelope: appleEnvelope,
                        adjustedSnapshots: appleSnapshots,
                        inferenceId: inferenceId
                    )
                }
                if let summary = await summarizeWithApple(
                    envelope: appleEnvelope
                ) {
                    appleSummary = summary
                }
            }
        }
        if let appleSummary {
            return appleSummary
        }

        guard let envelopeParts = await makeSummarizerEnvelope(
            request: request,
            provider: provider,
            dropLastHistoryEntry: dropLastHistoryEntry
        ) else {
            return nil
        }
        let (envelope, adjustedSnapshots) = envelopeParts

        let logProviderFallback = provider.kind != .apple
        switch provider.kind {
        case .apple, .ollama, .openAICompatible, .anthropic:
            return await summarizeWithProviderSession(
                request: request,
                provider: provider,
                envelope: envelope,
                adjustedSnapshots: adjustedSnapshots,
                isProviderFallback: logProviderFallback,
                inferenceId: inferenceId
            )
        case .serverBacked, .whisper:
            return nil
        }
    }

    private func summarizeWithApple(
        envelope: PromptEnvelope
    ) async -> String? {
        guard let prompt = envelope.history.last(where: { $0.role == .user }) else {
            return nil
        }
        let transcriptUtils = AppleTranscriptUtils()
        guard let transcript = transcriptUtils.transcript(
            systemPrompts: envelope.systemPrompts,
            history: Array(envelope.history.dropLast()),
            dropLastHistoryEntry: false
        ) else {
            return nil
        }
        let summarizer = overflowSummarizer ?? AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: languageResolver,
            logger: logger
        )

        return await summarizer.summarizeHistory(
            transcript: transcript,
            prompt: prompt.content
        )
    }

    private func summarizeWithProviderSession(
        request: InferenceRequest,
        provider: ProviderSnapshot,
        envelope: PromptEnvelope,
        adjustedSnapshots: [MessageSnapshot],
        isProviderFallback: Bool = false,
        inferenceId: UUID? = nil
    ) async -> String? {
        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: request.responseID ?? UUID(),
            requestID: request.requestID ?? UUID(),
            replyToMessageID: request.replyToMessageID ?? UUID(),
            items: [],
            modelID: request.model,
            params: request.params,
            history: adjustedSnapshots,
            promptEnvelope: envelope,
            promptMode: request.promptMode
        )

        let metadata: Logger.Metadata = [
            "conversationId": .string(request.conversationId.uuidString),
            "providerKind": .string(provider.kind.rawValue)
        ]

        do {
            let summary = try await inferenceSessions.withActiveLlmSession(
                capability: .llm
            ) { session in
                try await session.summarize(
                    request: inferenceRequest,
                    promptEnvelope: envelope
                )
            }
            if isProviderFallback {
                logger.info(
                    "Provider summary fallback succeeded",
                    metadata: metadata
                )
            }
            return summary
        } catch is CancellationError {
            if let inferenceId,
               await runtimeStore.matches(
                   conversationId: request.conversationId,
                   inferenceId: inferenceId
               ) == false,
               let activeInferenceId = await runtimeStore.activeInferenceId(
                   for: request.conversationId
               ),
               activeInferenceId != inferenceId {
                var cancellationMetadata = metadata
                cancellationMetadata["inferenceId"] = .string(inferenceId.uuidString)
                cancellationMetadata["activeInferenceId"] = .string(activeInferenceId.uuidString)
                logger.info(
                    "Provider summary cancelled due to newer inference",
                    metadata: cancellationMetadata
                )
            }
            return nil
        } catch {
            var errorMetadata = metadata
            errorMetadata["error"] = .string(String(describing: error))
            logger.error(
                isProviderFallback ? "Provider summary fallback failed" : "Provider summary failed",
                metadata: errorMetadata
            )
            return nil
        }
    }

    private func makeSummarizerEnvelope(
        request: InferenceRequest,
        provider: ProviderSnapshot,
        dropLastHistoryEntry: Bool,
        tokenizerOverride: PromptOrchestratorConfig.TokenCounter? = nil
    ) async -> (PromptEnvelope, [MessageSnapshot])? {
        guard let config = promptConfigResolver(provider, request.params) else {
            return nil
        }
        let contextWindow = min(
            config.maxPromptTokens,
            ProviderDefaults.LLM.safeMinimumPromptTokens
        )
        let summarizerConfig = PromptOrchestratorConfig(
            maxPromptTokens: contextWindow,
            tokenizer: tokenizerOverride ?? config.tokenizer
        )
        let language = await languageResolver()

        var adjustedSnapshots = request.history
        if dropLastHistoryEntry {
            _ = adjustedSnapshots.popLast()
        }
        var augmentedHistory = adjustedSnapshots
        augmentedHistory.append(
            MessageSnapshot(
                id: UUID(),
                conversationId: request.conversationId,
                seq: 0,
                isDeleted: false,
                role: .user,
                origin: .text,
                text: AppleStatefulPromptAssembler.summarizerPrompt,
                createdAt: dateProvider.now(),
                updatedAt: dateProvider.now()
            )
        )

        let envelope = await promptOrchestrator.makeEnvelope(
            mode: request.promptMode,
            language: language,
            history: augmentedHistory,
            params: request.params,
            config: summarizerConfig,
            provider: provider
        )

        return (envelope, adjustedSnapshots)
    }

    func makeSummarizerEnvelope(
        provider: ProviderSnapshot,
        systemPrompts: [PromptChunk],
        historyChunks: [PromptChunk],
        mode: PromptMode,
        params: LLMParams?,
        tokenizerOverride: PromptOrchestratorConfig.TokenCounter? = nil
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(provider, params) else {
            return nil
        }
        let contextWindow = min(
            config.maxPromptTokens,
            ProviderDefaults.LLM.safeMinimumPromptTokens
        )
        let summarizerConfig = PromptOrchestratorConfig(
            maxPromptTokens: contextWindow,
            tokenizer: tokenizerOverride ?? config.tokenizer
        )
        let trailingPrompt = PromptChunk(
            role: .user,
            content: AppleStatefulPromptAssembler.summarizerPrompt
        )
        let trimmedHistory = await promptOrchestrator.trimHistoryByTokens(
            systemPrompts: systemPrompts,
            history: historyChunks,
            trailingPrompt: trailingPrompt,
            params: params,
            config: summarizerConfig
        )

        var augmentedHistory = trimmedHistory
        augmentedHistory.append(trailingPrompt)

        return PromptEnvelope(
            mode: mode,
            language: .appPreferred,
            systemPrompts: systemPrompts,
            history: augmentedHistory,
            numKeepTokens: nil
        )
    }

    private func appleSummarizationAvailable() -> Bool {
        SystemLanguageModel.default.availability == .available
    }

    private func appleTokenizer(params: LLMParams?) -> PromptOrchestratorConfig.TokenCounter? {
        let appleSnapshot = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .apple,
            label: "Apple",
            baseURL: ""
        )
        return promptConfigResolver(appleSnapshot, params)?.tokenizer
    }
}
