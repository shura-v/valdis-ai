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
        let cappedHistory = historyAfterCheckpoint(from: request.history)
        guard let latestUser = latestUserChunk(from: cappedHistory) else {
            logger.error(
                "Missing latest user message for stateful prompt",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(request.responseID?.uuidString ?? "")
                ]
            )
            return nil
        }

        if await runtimeStore.existingConversationSession(for: request.conversationId) != nil {
            if #available(iOS 26, macOS 26, *) {
                if let sessionPrompt = await updatedPromptForExistingSession(
                    request: request,
                    mode: mode,
                    cappedHistory: cappedHistory,
                    latestUser: latestUser,
                    summaryText: latestSummaryCheckpoint(from: request.history)
                ) {
                    return sessionPrompt
                }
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
@available(iOS 26, macOS 26, *)
final class AppleStatefulSessionBox: StatefulSession, @unchecked Sendable {
    let session: LanguageModelSession
    let tools: [any Tool]
    let enabledToolNames: [String]

    init(
        _ session: LanguageModelSession,
        tools: [any Tool] = [],
        enabledToolNames: [String] = []
    ) {
        self.session = session
        self.tools = tools
        self.enabledToolNames = enabledToolNames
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
        let globalSystemPrompt = mergedGlobalSystemPrompt(
            base: request.globalSystemPrompt,
            tools: request.tools
        )
        let envelope = await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: history,
            params: request.params,
            globalSystemPrompt: globalSystemPrompt,
            config: config,
            provider: request.session.provider
        )
        return envelope
    }

    private func mergedGlobalSystemPrompt(
        base: String?,
        tools: [ToolDefinitionDTO]
    ) -> String? {
        let toolInstructions = enabledToolPromptInstructions(for: tools)
        guard toolInstructions.isEmpty == false else {
            return base
        }
        guard let base = base?.trimmingCharacters(in: .whitespacesAndNewlines), base.isEmpty == false else {
            return toolInstructions.joined(separator: "\n\n")
        }
        return ([base] + toolInstructions).joined(separator: "\n\n")
    }

    @available(iOS 26, macOS 26, *)
    private func updatedPromptForExistingSession(
        request: InferenceRequest,
        mode: PromptMode,
        cappedHistory: [MessageSnapshot],
        latestUser: PromptChunk,
        summaryText: String?
    ) async -> StatefulPrompt? {
        guard let sessionBox = await runtimeStore.conversationSession(for: request.conversationId) as? AppleStatefulSessionBox else {
            return nil
        }
        let parsed = AppleTranscriptUtils().extract(
            transcript: sessionBox.session.transcript,
            dropLastUser: false
        )
        guard let baseEnvelope = await makeBasePromptEnvelope(
            for: request,
            mode: mode,
            history: cappedHistory
        ) else {
            return nil
        }
        let rebuiltInstructions = makeInstructions(
            systemPrompts: baseEnvelope.systemPrompts,
            summaryText: summaryText
        )
        let rebuiltTranscriptHistory = await makeTranscriptHistory(
            for: request,
            instructions: rebuiltInstructions,
            history: cappedHistory,
            latestUser: latestUser
        )
        let requestedToolNames = enabledToolNames(from: request.tools)
        let didToolsChange = sessionBox.enabledToolNames != requestedToolNames
        guard didToolsChange || rebuiltInstructions != parsed.instructions else {
            return nil
        }
        return StatefulPrompt(
            instructions: rebuiltInstructions,
            userText: latestUser.content,
            transcriptHistory: rebuiltTranscriptHistory
        )
    }

    private func enabledToolNames(from tools: [ToolDefinitionDTO]) -> [String] {
        tools
            .filter(\.enabled)
            .map(\.name)
            .sorted()
    }

    func resolveInitialSummary(
        for request: InferenceRequest,
        baseEnvelope: PromptEnvelope,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> String? {
        let historyForSummary = Array(request.history.dropLast())
        if historyForSummary.isEmpty { return nil }

        guard #available(iOS 26, macOS 26, *) else {
            return nil
        }
        guard let summaryText = await summarizer.summarizeHistoryAvailable(
            conversationId: request.conversationId,
            snapshots: historyForSummary,
            mode: mode,
            params: request.params,
            provider: request.session.provider,
            dropLastHistoryEntry: true
        ) else { return nil }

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
                metadata: [
                    "summaryChars": .stringConvertible(trimmedSummary.count),
                    "summaryBytes": .stringConvertible(trimmedSummary.utf8.count)
                ]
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
        let chats = history.filter { $0.kind == .chat }
        return Array(chats.suffix(100))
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

        let tailBudget = max(1, config.maxPromptTokens / 4)
        let trimmingConfig = PromptOrchestratorConfig(
            maxPromptTokens: tailBudget,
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
