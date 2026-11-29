import Foundation

extension LocalMessageFacet {
    func runHttpTurn(for request: InferenceRequest, source: LocalMessageRequest, responseID: UUID, session: LlmSession, admission: UInt64) async throws {
        guard let promptContext, let requestID = request.requestID else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init([
                    "source": "LocalMessageFacet.runHttpTurn",
                    "reason": promptContext == nil ? "Missing promptContext" : "Missing requestID"
                ])
            )
        }
        let conversationID = request.conversationId
        let now = dateProvider.now
        let execution = toolExecution
        let ids = idGenerator
        let handler = inferenceEventHandler
        try await session.runHttpTurn(conversationID: conversationID, responseID: responseID, now: now) { [self] http, inferenceID in
            let request = try await prepareInferenceRequest(request, source: source, httpAdmission: admission)
            let envelope = try await promptContext.prepare(request: request, session: session)
            try Task.checkCancellation()
            let input = LlmInferenceRequest(
                conversationID: conversationID, responseID: responseID, requestID: requestID,
                replyToMessageID: request.replyToMessageID, modelID: request.model, params: request.params,
                promptEnvelope: envelope, promptMode: request.promptMode, tools: request.tools
            )
            return try await http.complete(input) { proposal in
                try Task.checkCancellation()
                let callID = ids.next()
                @Sendable func event(_ phase: InferenceToolCallPhase, detail: String? = nil) -> InferenceToolCallEvent {
                    .init(conversationID: conversationID, responseID: responseID, toolCallID: callID,
                          providerToolCallID: proposal.id, toolName: proposal.toolName, arguments: proposal.arguments,
                          phase: phase, detail: detail, updatedAt: now())
                }
                let started = event(.started)
                await handler.handle(event: .toolCall(started), request: request, responseId: responseID)
                let outcome = try await execution.execute(started, request: request, runtimeStore: http.runtimeStore, inferenceId: inferenceID, now: now)
                try Task.checkCancellation()
                let finished: InferenceToolCallEvent
                switch outcome {
                case .success: finished = event(.completed)
                case let .recoverable(_, error), let .failure(error): finished = event(.failed, detail: error.userFacingMessage)
                }
                await handler.handle(event: .toolCall(finished), request: request, responseId: responseID)
                return outcome
            }
        } finish: { event in
            if let event {
                await handler.handle(event: event, request: request, responseId: responseID)
            } else {
                // Superseded turns must release their own state without publishing idle.
                await handler.ephemeralStateStore.clear(responseID: responseID)
            }
        }
    }
}
