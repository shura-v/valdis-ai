import Foundation
import Logging

extension InferenceRunner {
    func runStateless(
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
    ) async throws -> LlmResponseResult {
        if let proactiveResult = await handleProactiveSummary(
            statefulPrompt: nil,
            request: request,
            requestId: requestId,
            replyToMessageID: replyToMessageID,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: currentState
        ) {
            return proactiveResult
        }

        let promptEnvelope = await makeBasePromptEnvelope(
            for: request,
            mode: request.promptMode
        )

        guard await runtimeStore.matches(
            conversationId: request.conversationId,
            inferenceId: inferenceId
        ) else {
            logger.debug(
                "Skipping stale inference start",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                ]
            )
            throw CancellationError()
        }

        var startMetadata: Logger.Metadata = [
            "conversationId": .string(request.conversationId.uuidString),
            "responseId": .string(responseId.uuidString),
            "model": .string(request.model),
            "hasParams": .stringConvertible(request.params != nil),
            "promptMode": .string(request.promptMode.rawValue),
        ]
        if let params = request.params {
            startMetadata.merge(loggerMetadata(for: params)) { current, _ in current }
        }
        if let promptEnvelope {
            startMetadata["systemPromptCount"] = .stringConvertible(promptEnvelope.systemPrompts.count)
            startMetadata["historyCount"] = .stringConvertible(promptEnvelope.history.count)
            if let numKeep = promptEnvelope.numKeepTokens {
                startMetadata["numKeepTokens"] = .stringConvertible(numKeep)
            }
        }
        logger.debug(
            "Starting inference",
            metadata: startMetadata
        )

        let inferenceRequest = LlmInferenceRequest(
            conversationID: request.conversationId,
            responseID: responseId,
            requestID: requestId,
            replyToMessageID: replyToMessageID,
            items: [],
            modelID: request.model,
            params: request.params,
            history: request.history,
            promptEnvelope: promptEnvelope,
            promptMode: request.promptMode
        )
        return try await inferenceSessions.runInference(
            InferenceCommand(sessionState: currentState, request: inferenceRequest)
        )
    }
}
