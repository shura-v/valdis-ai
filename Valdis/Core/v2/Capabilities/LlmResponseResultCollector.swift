import Foundation

struct LlmResponseResultCollector: Sendable {
    typealias ErrorPayloadProvider = @Sendable (_ message: String) -> RealtimeErrorPayload

    private let dateProvider: @Sendable () -> Date
    private let errorPayloadProvider: ErrorPayloadProvider

    init(
        dateProvider: @escaping @Sendable () -> Date,
        errorPayloadProvider: @escaping ErrorPayloadProvider
    ) {
        self.dateProvider = dateProvider
        self.errorPayloadProvider = errorPayloadProvider
    }

    func collectResponse(
        from events: AsyncStream<LlmSessionEvent>,
        request: LlmInferenceRequest
    ) async -> LlmResponseResult {
        var message: ConversationItemAddedEvent?

        for await event in events {
            if Task.isCancelled {
                return .cancelled(
                    ConversationResponseCancelledEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        updatedAt: dateProvider()
                    )
                )
            }

            switch event {
            case let .conversationItemAdded(payload):
                message = payload

            case let .conversationItemUpdated(payload):
                message = ConversationItemAddedEvent(
                    conversation_id: payload.conversation_id,
                    message: payload.message
                )

            case let .responseCompleted(payload):
                guard let message else {
                    let failure = ConversationResponseFailedEvent(
                        conversationID: payload.conversationID,
                        responseID: payload.responseID,
                        error: errorPayloadProvider("Assistant response missing"),
                        updatedAt: dateProvider()
                    )
                    return .failed(failure)
                }
                return .completed(message: message, completion: payload)

            case let .responseFailed(payload):
                return .failed(payload)

            case let .responseCancelled(payload):
                return .cancelled(payload)

            case .connected,
                 .disconnected,
                 .error,
                 .conversationCreated,
                 .conversationUpdated,
                 .conversationDeleted,
                 .conversationListResponse,
                 .providerTagsResponse,
                 .responseCreated,
                 .unknown:
                break
            }
        }

        if Task.isCancelled {
            return .cancelled(
                ConversationResponseCancelledEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    updatedAt: dateProvider()
                )
            )
        }

        let failure = ConversationResponseFailedEvent(
            conversationID: request.conversationID,
            responseID: request.responseID,
            error: errorPayloadProvider("Response stream ended without completion"),
            updatedAt: dateProvider()
        )
        return .failed(failure)
    }
}
