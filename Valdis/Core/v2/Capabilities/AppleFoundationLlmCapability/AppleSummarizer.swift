import Foundation
import FoundationModels
import Logging

struct AppleSummarizer {
    private let promptOrchestrator: PromptOrchestrator
    private let promptConfigResolver:
        @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    private let languageResolver: @Sendable () async -> String
    private let summarizeClosure: @Sendable (_ transcript: Transcript, _ prompt: String) async throws -> String
    private let transcriptUtils = AppleTranscriptUtils()
    private let logger: Logger

    init(
        promptOrchestrator: PromptOrchestrator,
        promptConfigResolver:
            @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?,
        languageResolver: @escaping @Sendable () async -> String,
        summarizeClosure: @escaping @Sendable (_ transcript: Transcript, _ prompt: String) async throws -> String = {
            try await AppleSummarizer.defaultSummarize(transcript: $0, prompt: $1)
        },
        logger: Logger = Logger(label: "Capabilities.AppleSummarizer")
    ) {
        self.promptOrchestrator = promptOrchestrator
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.summarizeClosure = summarizeClosure
        self.logger = logger
    }

    func summarize(
        transcript: Transcript,
        prompt: String = AppleStatefulPromptAssembler.summarizerPrompt
    ) async throws -> String {
        try await summarizeClosure(transcript, prompt)
    }

    func summarize(
        conversationId: UUID,
        history: [MessageSnapshot],
        mode: PromptMode,
        params: LLMParams?,
        provider: ProviderSnapshot?,
        dropLastHistoryEntry: Bool
    ) async -> String? {
        guard let envelope = await trimmedEnvelope(
            conversationId: conversationId,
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
        do {
            return try await summarize(transcript: transcript)
        } catch is CancellationError {
            return nil
        } catch {
            logger.error(
                "Failed to generate summary",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }

    func summarize(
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
        do {
            return try await summarize(transcript: transcript)
        } catch is CancellationError {
            return nil
        } catch {
            logger.error(
                "Failed to generate summary",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }
}

private extension AppleSummarizer {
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
                text: AppleStatefulPromptAssembler.summarizerPrompt,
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
        transcriptUtils.transcript(
            systemPrompts: systemPrompts,
            history: history,
            dropLastHistoryEntry: dropLastHistoryEntry
        )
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
        Logger(label: "Capabilities.AppleSummarizer").debug(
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
                "systemPrompts": .string(envelope.systemPrompts.map(\.content).joined(separator: " | ")),
                "history": .string(envelope.history.map(\.content).joined(separator: " | "))
            ]
        )
    }
}
