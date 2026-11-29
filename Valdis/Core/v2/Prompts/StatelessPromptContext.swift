import Foundation
import Logging

/// Prepares application history and summary checkpoints; never starts the chat response.
struct StatelessPromptContext: Sendable {
    let promptOrchestrator: PromptOrchestrator
    let promptConfigResolver: @Sendable (ProviderSnapshot?, LLMParams?) -> PromptOrchestratorConfig?
    let languageResolver: @Sendable () async -> String
    let defaultSummarizer: (any LlmSummarizer)?
    let conversationRepo: ConversationRepo
    let messageRepo: MessageRepo
    let eventEmitter: any RealtimeEventEmitting
    let idGenerator: IdGenerator
    let dateProvider: DateProvider
    let logger: Logger

    func prepare(request: InferenceRequest, session: LlmSession) async throws -> PromptEnvelope {
        var summary: String?
        if await shouldProactivelySummarizeStateless(request: request), let provider = request.session.provider,
           let (envelope, history) = await makeSummarizerEnvelope(request: request, provider: provider, dropLastHistoryEntry: true) {
            try Task.checkCancellation()
            let input = LlmInferenceRequest(conversationID: request.conversationId, responseID: request.responseID ?? idGenerator.next(), requestID: request.requestID ?? idGenerator.next(), replyToMessageID: request.replyToMessageID, modelID: request.model, params: request.params, history: history, promptEnvelope: envelope)
            let text = try await summarize(input, envelope: envelope, session: session).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !text.isEmpty else { throw AppError(code: .inference(.summaryUnavailable)) }
            await persistSummaryCheckpoint(conversationId: request.conversationId, text: text)
            summary = text
        }
        try Task.checkCancellation()
        guard let envelope = await makeStatelessPromptEnvelope(for: request, newSummary: summary) else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init([
                    "source": "StatelessPromptContext.prepare",
                    "reason": "Missing trailing user message",
                    "history_count": String(request.history.count)
                ])
            )
        }
        return envelope
    }

    func summarize(_ request: LlmInferenceRequest, envelope: PromptEnvelope, session: LlmSession) async throws -> String {
        if let defaultSummarizer {
            do {
                return try await defaultSummarizer.summarize(request: request, promptEnvelope: envelope)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                logger.error("Default summarizer failed; using active provider", metadata: ["conversationId": "\(request.conversationID)", "error": "\(error)"])
            }
        }
        return try await session.summarize(request: request, promptEnvelope: envelope)
    }

    func resolvedPromptLanguage(for request: InferenceRequest) async -> String {
        if let language = request.languageCode?.nonEmpty { return language }
        return await languageResolver()
    }
}

extension InferenceRunner {
    nonisolated var promptContext: StatelessPromptContext {
        .init(promptOrchestrator: promptOrchestrator, promptConfigResolver: promptConfigResolver, languageResolver: languageResolver, defaultSummarizer: defaultSummarizer, conversationRepo: conversationRepo, messageRepo: messageRepo, eventEmitter: eventEmitter, idGenerator: idGenerator, dateProvider: dateProvider, logger: logger)
    }
}
