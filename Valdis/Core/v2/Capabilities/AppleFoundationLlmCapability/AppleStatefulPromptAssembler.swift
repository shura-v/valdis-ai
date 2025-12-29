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
    private let logger: Logger

    init(
        runtimeStore: ConversationRuntimeStore,
        promptOrchestrator: PromptOrchestrator,
        promptConfigResolver: @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?,
        languageResolver: @escaping @Sendable () async -> String,
        logger: Logger = Logger(label: "Capabilities.AppleStatefulPromptAssembler")
    ) {
        self.runtimeStore = runtimeStore
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.logger = logger
    }

    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt? {
        if await runtimeStore.existingConversationSession(for: request.conversationId) != nil {
            guard let latestUser = latestUserChunk(from: request.history) else {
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
            mode: mode
        ) else { return nil }
        let summaryText = await resolveInitialSummary(
            for: request,
            baseEnvelope: baseEnvelope,
            mode: mode,
            inferenceId: inferenceId
        )
        guard let latestUser = latestUserChunk(from: request.history) else {
            logger.error(
                "Missing latest user message for stateful init",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(request.responseID?.uuidString ?? "")
                ]
            )
            return nil
        }
        let instructionsText = makeInstructionsText(
            systemPrompts: baseEnvelope.systemPrompts,
            summaryText: summaryText
        )
        return StatefulPrompt(
            instructions: instructionsText,
            userText: latestUser.content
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

private extension AppleStatefulPromptAssembler {
    func makeBasePromptEnvelope(
        for request: InferenceRequest,
        mode: PromptMode
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(request.session.provider, request.params) else {
            return nil
        }
        let language = await languageResolver()
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: [],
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

        let instructions = makeInstructionsText(
            systemPrompts: baseEnvelope.systemPrompts,
            summaryText: nil
        )
        guard let session = await makeSummarizerSession(instructions: instructions) else {
            return nil
        }

        guard let trimmedHistory = await trimmedHistoryForSummary(
            history: historyForSummary,
            mode: mode,
            params: request.params,
            provider: request.session.provider
        ) else {
            return nil
        }

        let prompt = makeSummaryPrompt(history: trimmedHistory)
        let summaryText: String?
        do {
            summaryText = try await streamTextResponse(
                from: session,
                prompt: prompt
            )
        } catch {
            logger.error(
                "Failed to generate summary",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            summaryText = nil
        }

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            return nil
        }

        return summaryText?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func latestUserChunk(from history: [MessageSnapshot]) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return PromptChunk(role: .user, content: trimmed)
    }

    func makeInstructionsText(
        systemPrompts: [PromptChunk],
        summaryText: String?
    ) -> String {
        var prompts = systemPrompts
        if let summaryText, summaryText.isEmpty == false {
            prompts.append(PromptChunk(role: .system, content: summaryText))
        }
        return prompts.map(\.content).joined(separator: "\n\n")
    }

    func makeSummaryPrompt(history: [PromptChunk]) -> String {
        let filtered = history.filter { chunk in
            switch chunk.role {
            case .system:
                return false
            case .user, .assistant:
                return true
            }
        }
        var lines: [String] = filtered.map { chunk in
            let role: String
            switch chunk.role {
            case .user:
                role = "User"
            case .assistant:
                role = "Assistant"
            case .system:
                role = "System"
            }
            return "\(role): \(chunk.content)"
        }
        lines.append("Summarize the conversation above concisely for future turns.")
        return lines.joined(separator: "\n\n")
    }

    func trimmedHistoryForSummary(
        history: [MessageSnapshot],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?
    ) async -> [PromptChunk]? {
        guard let config = promptConfigResolver(provider, params) else {
            logger.error(
                "Missing prompt config for summarizer trimming",
                metadata: [
                    "providerKind": .string(provider?.kind.rawValue ?? "unknown")
                ]
            )
            return nil
        }
        let language = await languageResolver()
        let envelope = await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: history,
            params: params,
            config: config
        )
        return envelope.history
    }

    func makeSummarizerSession(
        instructions: String
    ) async -> LanguageModelSession? {
        guard SystemLanguageModel.default.availability == .available else {
            return nil
        }
        let session = LanguageModelSession(model: SystemLanguageModel.default) {
            instructions
        }
        return session
    }

    func streamTextResponse(
        from session: LanguageModelSession,
        prompt: String
    ) async throws -> String {
        let responseStream = session.streamResponse(
            to: prompt,
            options: GenerationOptions()
        )
        var buffer = ""
        for try await snapshot in responseStream {
            try Task.checkCancellation()
            buffer.append(snapshot.content)
        }
        guard buffer.isEmpty == false else {
            throw ProviderError.operationFailed("Response stream returned no content")
        }
        return buffer
    }
}
