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
    private let summarize: @Sendable (_ transcript: Transcript, _ prompt: String) async throws -> String
    private let logger: Logger

    init(
        runtimeStore: ConversationRuntimeStore,
        promptOrchestrator: PromptOrchestrator,
        promptConfigResolver: @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?,
        languageResolver: @escaping @Sendable () async -> String,
        summarize: @escaping @Sendable (_ transcript: Transcript, _ prompt: String) async throws -> String = {
            try await AppleStatefulPromptAssembler.defaultSummarize(transcript: $0, prompt: $1)
        },
        logger: Logger = Logger(label: "Capabilities.AppleStatefulPromptAssembler")
    ) {
        self.runtimeStore = runtimeStore
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.summarize = summarize
        self.logger = logger
    }

    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt? {
        let replayHistory = historyAfterCheckpoint(from: request.history)

        if await runtimeStore.existingConversationSession(for: request.conversationId) != nil {
            guard let latestUser = latestUserChunk(from: replayHistory) else {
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
            history: replayHistory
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
        guard let latestUser = latestUserChunk(from: replayHistory) else {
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
        return StatefulPrompt(
            instructions: instructionsText,
            userText: latestUser.content,
            summary: summaryText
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

        guard let trimmedEnvelope = await trimmedSummarizerEnvelope(
            conversationId: request.conversationId,
            history: historyForSummary,
            mode: mode,
            params: request.params,
            provider: request.session.provider
        ) else {
            return nil
        }
        logger.debug(
            "(Inference) (summarize) trimmed history",
            metadata: [
                "systemPrompts": .string(trimmedEnvelope.systemPrompts.map(\.content).joined(separator: " | ")),
                "history": .string(trimmedEnvelope.history.map(\.content).joined(separator: " | "))
            ]
        )

        guard let summarizerTranscript = transcript(
            systemPrompts: trimmedEnvelope.systemPrompts,
            history: trimmedEnvelope.history,
            dropLastHistoryEntry: true
        ) else {
            return nil
        }

        let summaryText: String?
        do {
            summaryText = try await summarize(summarizerTranscript, Self.summarizerPrompt)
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

        let trimmedSummary = summaryText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedSummary, trimmedSummary.isEmpty == false {
            logger.debug(
                "(Inference) (summarize) summary ready",
                metadata: ["summary": .string(trimmedSummary)]
            )
        }
        return trimmedSummary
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

    func trimmedSummarizerEnvelope(
        conversationId: UUID,
        history: [MessageSnapshot],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?
    ) async -> PromptEnvelope? {
        guard let config = resolveConfig(
            provider: provider,
            params: params,
            context: "Apple summarizer trimming"
        ) else { return nil }
        let language = await languageResolver()
        var augmentedHistory = history
        augmentedHistory.append(
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationId,
                seq: 0,
                isDeleted: false,
                role: .user,
                origin: .text,
                text: Self.summarizerPrompt,
                createdAt: Date(),
                updatedAt: Date()
            )
        )
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: augmentedHistory,
            params: params,
            config: config
        )
    }

    func makeSummarizerSession(
        transcript: Transcript
    ) async -> LanguageModelSession? {
        guard SystemLanguageModel.default.availability == .available else {
            return nil
        }
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        return session
    }

    static func streamTextResponse(
        from session: LanguageModelSession,
        prompt: String
    ) async throws -> String {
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
        return latestContent
    }

    static func defaultSummarize(
        transcript: Transcript,
        prompt: String
    ) async throws -> String {
        guard SystemLanguageModel.default.availability == .available else {
            throw ProviderError.capabilityUnavailable("Apple Intelligence unavailable.")
        }
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        Logger(label: "Capabilities.AppleStatefulPromptAssembler").debug(
            "(Inference) (summarize) streamResponse start",
            metadata: [
                "prompt": .string(prompt),
                "transcript": .string(String(describing: transcript))
            ]
        )
        return try await streamTextResponse(
            from: session,
            prompt: prompt
        )
    }

    func transcript(
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        dropLastHistoryEntry: Bool
    ) -> Transcript? {
        let historyEntries = makeHistoryEntries(
            from: history,
            dropLast: dropLastHistoryEntry
        )
        let instructionEntries = systemPrompts.compactMap { prompt in
            makeEntry(role: "instructions", text: prompt.content, includeOptions: false)
        }
        let entries = instructionEntries + historyEntries
        let json: [String: Any] = [
            "version": 1,
            "type": "FoundationModels.Transcript",
            "transcript": [
                "entries": entries
            ]
        ]
        guard JSONSerialization.isValidJSONObject(json) else {
            logger.error("Invalid transcript JSON payload")
            return nil
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(Transcript.self, from: data)
        } catch {
            logger.error(
                "Failed to decode Transcript",
                metadata: [
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }

    func makeHistoryEntries(
        from history: [PromptChunk],
        dropLast: Bool
    ) -> [[String: Any]] {
        let shouldDropLast = dropLast && history.last?.content == Self.summarizerPrompt
        let filteredHistory: ArraySlice<PromptChunk> = shouldDropLast ? history.dropLast() : history[...]
        return filteredHistory.compactMap { chunk in
            switch chunk.role {
            case .user:
                return makeEntry(role: "user", text: chunk.content, includeOptions: true)
            case .assistant:
                return makeEntry(role: "response", text: chunk.content, includeOptions: false)
            case .system:
                return nil
            }
        }
    }

    func makeEntry(
        role: String,
        text: String,
        includeOptions: Bool
    ) -> [String: Any] {
        var entry: [String: Any] = [
            "role": role,
            "id": UUID().uuidString,
            "contents": [
                [
                    "id": UUID().uuidString,
                    "type": "text",
                    "text": text
                ]
            ]
        ]
        if includeOptions {
            entry["options"] = [String: Any]()
        }
        return entry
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
