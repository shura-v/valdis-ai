//
//  AppleStatefulPromptAssembler.swift
//  Valdis
//
//  Created by super on 28.12.2025.
//


import Foundation
import FoundationModels
import Logging

struct AppleStatefulPromptAssembler: StatefulPromptAssembling {
    static let summarizerPrompt = """
    Summarize the conversation above concisely for future turns.
    Return only the summary text, starting with "Conversation summary:".
    """

    private let runtimeStore: ConversationRuntimeStore
    private let promptOrchestrator: PromptOrchestrator
    private let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    private let languageResolver: @Sendable () async -> String
    private let summarizer: AppleSummarizer
    private let logger: Logger

    init(
        runtimeStore: ConversationRuntimeStore,
        promptOrchestrator: PromptOrchestrator,
        promptConfigResolver: @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?,
        languageResolver: @escaping @Sendable () async -> String,
        summarizer: AppleSummarizer? = nil,
        logger: Logger = Logger(label: "Capabilities.AppleStatefulPromptAssembler")
    ) {
        self.runtimeStore = runtimeStore
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.summarizer = summarizer ?? AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: languageResolver
        )
        self.logger = logger
    }

    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt? {
        let replayHistory = historyAfterCheckpoint(from: request.history)
        let cappedHistory = Array(replayHistory.suffix(100))

        if await runtimeStore.existingConversationSession(for: request.conversationId) != nil {
            guard let latestUser = latestUserChunk(from: cappedHistory) else {
                logger.error(
                    "Missing latest user message for stateful reuse",
                    metadata: [
                        "conversationId": .string(request.conversationId.uuidString),
                        "responseId": .string(request.responseID?.uuidString ?? "")
                    ]
                )
                return nil
            }
            return StatefulPrompt(
                instructions: nil,
                userText: latestUser.content
            )
        }

        guard let baseEnvelope = await makeBasePromptEnvelope(
            for: request,
            mode: mode,
            history: cappedHistory
        ) else { return nil }
        let summaryText: String?
        if let persisted = latestSummaryCheckpoint(from: request.history) {
            summaryText = persisted
        } else {
            summaryText = await resolveInitialSummary(
                for: request,
                baseEnvelope: baseEnvelope,
                mode: mode,
                inferenceId: inferenceId
            )
        }
        guard let latestUser = latestUserChunk(from: cappedHistory) else {
            logger.error(
                "Missing latest user message for stateful init",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(request.responseID?.uuidString ?? "")
                ]
            )
            return nil
        }
        let instructionsText = makeInstructions(
            systemPrompts: baseEnvelope.systemPrompts,
            summaryText: summaryText
        )
        let transcriptHistory = await makeTranscriptHistory(
            for: request,
            instructions: instructionsText,
            history: cappedHistory,
            latestUser: latestUser
        )
        return StatefulPrompt(
            instructions: instructionsText,
            userText: latestUser.content,
            summary: summaryText,
            transcriptHistory: transcriptHistory
        )
    }
}

/// Wraps `LanguageModelSession` to satisfy `StatefulSession`.
/// Not thread-safe — use only on `AppleFoundationLlmCapability` actor.
final class AppleStatefulSessionBox: StatefulSession, @unchecked Sendable {
    let session: LanguageModelSession

    init(_ session: LanguageModelSession) {
        self.session = session
    }
}

extension AppleStatefulPromptAssembler {
    func makeBasePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode,
        history: [MessageSnapshot]
    ) async -> PromptEnvelope? {
        guard let config = resolveConfig(
            provider: request.session.provider,
            params: request.params,
            context: "Apple stateful prompt"
        ) else { return nil }
        let language = await languageResolver()
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: history,
            params: request.params,
            config: config
        )
    }

    func resolveInitialSummary(
        for request: InferenceRequest,
        baseEnvelope: PromptEnvelope,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> String? {
        let historyForSummary = Array(request.history.dropLast())
        if historyForSummary.isEmpty { return nil }

        guard let summaryText = await summarizer.summarizeHistory(
            conversationId: request.conversationId,
            snapshots: historyForSummary,
            mode: mode,
            params: request.params,
            provider: request.session.provider,
            dropLastHistoryEntry: true
        ) else {
            return nil
        }

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        let trimmedSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSummary.isEmpty == false {
            logger.debug(
                "(Inference) (summarize) summary ready",
                metadata: ["summary": .string(trimmedSummary)]
            )
        }
        return trimmedSummary.isEmpty ? summaryText : trimmedSummary
    }

    func latestUserChunk(from history: [MessageSnapshot]) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return PromptChunk(role: .user, content: trimmed)
    }

    func historyAfterCheckpoint(from history: [MessageSnapshot]) -> [MessageSnapshot] {
        guard let checkpoint = history.reversed().first(where: { $0.kind == .summaryCheckpoint }) else {
            return history.filter { $0.kind == .chat }
        }
        return history.filter { snapshot in
            guard snapshot.kind == .chat else { return false }
            if snapshot.createdAt != checkpoint.createdAt {
                return snapshot.createdAt > checkpoint.createdAt
            }
            if snapshot.seq != checkpoint.seq {
                return snapshot.seq > checkpoint.seq
            }
            return snapshot.id.uuidString.lowercased() > checkpoint.id.uuidString.lowercased()
        }
    }

    func latestSummaryCheckpoint(from history: [MessageSnapshot]) -> String? {
        let trimmed = history
            .reversed()
            .first(where: { $0.kind == .summaryCheckpoint })?
            .text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, trimmed.isEmpty == false else { return nil }
        return trimmed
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

    func makeTranscriptHistory(
        for request: InferenceRequest,
        instructions: [String],
        history: [MessageSnapshot],
        latestUser: PromptChunk
    ) async -> [PromptChunk] {
        guard let config = resolveConfig(
            provider: request.session.provider,
            params: request.params,
            context: "Apple stateful transcript"
        ) else {
            return []
        }

        let tailBudget = max(1, config.contextWindowTokens / 4)
        let trimmingConfig = PromptOrchestratorConfig(
            contextWindowTokens: tailBudget,
            tokenizer: config.tokenizer
        )

        var historyChunks = promptOrchestrator.makeHistoryChunks(history)
        if let lastUserIndex = historyChunks.lastIndex(where: { $0.role == .user }) {
            historyChunks.remove(at: lastUserIndex)
        }

        let instructionChunks = instructions.map { PromptChunk(role: .system, content: $0) }
        let trimmed = await promptOrchestrator.trimHistoryByTokens(
            systemPrompts: instructionChunks,
            history: historyChunks,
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

    func resolveConfig(
        provider: ProviderSnapshot?,
        params: LLMParams?,
        context: String
    ) -> PromptOrchestratorConfig? {
        guard let config = promptConfigResolver(provider, params) else {
#if DEBUG
            preconditionFailure("Missing prompt config for \(context)")
#else
            logger.error(
                "Missing prompt config",
                metadata: [
                    "context": .string(context),
                    "providerKind": .string(provider?.kind.rawValue ?? "unknown")
                ]
            )
            return nil
#endif
        }
        return config
    }
}
