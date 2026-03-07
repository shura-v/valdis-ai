import Foundation
import FoundationModels
import Logging

struct AppleSummarizer: Sendable {
    private let promptOrchestrator: PromptOrchestrator
    private let promptConfigResolver:
        @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    private let languageResolver: @Sendable () async -> String
    private let summarizeClosure: @Sendable (_ transcriptPayload: Any, _ prompt: String) async throws -> String
    private let logger: Logger

    init(
        promptOrchestrator: PromptOrchestrator,
        promptConfigResolver:
            @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?,
        languageResolver: @escaping @Sendable () async -> String,
        summarizeClosure: @escaping @Sendable (_ transcriptPayload: Any, _ prompt: String) async throws -> String = {
            try await AppleSummarizer.defaultSummarize(transcriptPayload: $0, prompt: $1)
        },
        logger: Logger = Logger(label: "Capabilities.AppleSummarizer")
    ) {
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.summarizeClosure = summarizeClosure
        self.logger = logger
    }

    @available(iOS 26, macOS 26, *)
    func summarizeHistory(
        transcript: Transcript,
        prompt: String = SummarizerPrompt.text
    ) async -> String? {
        do {
            return try await summarizeClosure(transcript, prompt)
        } catch is CancellationError {
            return nil
        } catch {
            logger.error(
                "Failed to generate summary",
                metadata: [
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }

    @available(iOS 26, macOS 26, *)
    func summarizeHistoryAvailable(
        conversationId: UUID,
        snapshots: [MessageSnapshot],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?,
        dropLastHistoryEntry: Bool
    ) async -> String? {
        guard let envelope = await trimmedEnvelope(
            conversationId: conversationId,
            history: snapshots,
            mode: mode,
            params: params,
            provider: provider
        ) else {
            return nil
        }
        logTrimmedEnvelope(envelope)
        guard let transcript = transcript(
            systemPrompts: envelope.systemPrompts,
            history: envelope.history,
            dropLastHistoryEntry: dropLastHistoryEntry
        ) else {
            return nil
        }
        return await summarizeHistory(
            transcript: transcript,
            prompt: SummarizerPrompt.text
        )
    }

    @available(iOS 26, macOS 26, *)
    func summarizeHistoryAvailable(
        conversationId: UUID,
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?,
        dropLastHistoryEntry: Bool
    ) async -> String? {
        guard let envelope = await trimmedEnvelope(
            conversationId: conversationId,
            systemPrompts: systemPrompts,
            history: history,
            mode: mode,
            params: params,
            provider: provider
        ) else {
            return nil
        }
        logTrimmedEnvelope(envelope)
        guard let transcript = transcript(
            systemPrompts: envelope.systemPrompts,
            history: envelope.history,
            dropLastHistoryEntry: dropLastHistoryEntry
        ) else {
            return nil
        }
        return await summarizeHistory(
            transcript: transcript,
            prompt: SummarizerPrompt.text
        )
    }

    func trimmedEnvelope(
        conversationId: UUID,
        history: [MessageSnapshot],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?
    ) async -> PromptEnvelope? {
        guard let config = promptConfigResolver(
            provider,
            params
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
                text: SummarizerPrompt.text,
                createdAt: Date(),
                updatedAt: Date()
            )
        )
        return await promptOrchestrator.makeEnvelope(
            mode: mode,
            language: language,
            history: augmentedHistory,
            params: params,
            globalSystemPrompt: nil,
            config: config,
            provider: provider
        )
    }

    func trimmedEnvelope(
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
            content: SummarizerPrompt.text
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

    @available(iOS 26, macOS 26, *)
    func transcript(
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        dropLastHistoryEntry: Bool
    ) -> Transcript? {
        let transcriptUtils = AppleTranscriptUtils()
        return transcriptUtils.transcript(
            systemPrompts: systemPrompts,
            history: history,
            dropLastHistoryEntry: dropLastHistoryEntry
        )
    }

    static func defaultSummarize(
        transcriptPayload: Any,
        prompt: String
    ) async throws -> String {
        guard #available(iOS 26, macOS 26, *) else {
            throw ProviderError.capabilityUnavailable("Apple Intelligence requires iOS/macOS 26.")
        }
        guard let transcript = transcriptPayload as? Transcript else {
            throw ProviderError.operationFailed("Invalid transcript payload")
        }
        return try await defaultSummarize(
            transcript: transcript,
            prompt: prompt
        )
    }

    @available(iOS 26, macOS 26, *)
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
        Logger(label: "Capabilities.AppleSummarizer").debug(
            "(Inference) (summarize) streamResponse start",
            metadata: [
                "promptChars": .stringConvertible(prompt.count),
                "promptBytes": .stringConvertible(prompt.utf8.count),
                "transcript": .string("redacted")
            ]
        )
        return try await streamTextResponse(
            from: session,
            prompt: prompt
        )
    }

    @available(iOS 26, macOS 26, *)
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

    func logTrimmedEnvelope(_ envelope: PromptEnvelope) {
        logger.debug(
            "(Inference) (summarize) trimmed history",
            metadata: [
                "systemPromptCount": .stringConvertible(envelope.systemPrompts.count),
                "historyCount": .stringConvertible(envelope.history.count),
                "systemPromptChars": .stringConvertible(envelope.systemPrompts.reduce(0) { $0 + $1.content.count }),
                "historyChars": .stringConvertible(envelope.history.reduce(0) { $0 + $1.content.count })
            ]
        )
    }
}
