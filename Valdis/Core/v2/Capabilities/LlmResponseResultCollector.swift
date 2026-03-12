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
        from events: AsyncStream<InferenceEvent>,
        request: LlmInferenceRequest
    ) async -> LlmResponseResult {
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
            case let .completed(message, completion):
                return .completed(message: message, completion: completion)

            case let .failed(payload):
                return .failed(payload)

            case let .cancelled(payload):
                return .cancelled(payload)

            case .textDelta:
                break

            case let .toolCall(payload):
                return .failed(
                    ConversationResponseFailedEvent(
                        conversationID: request.conversationID,
                        responseID: request.responseID,
                        error: toolLoopRequiredPayload(from: payload),
                        updatedAt: dateProvider()
                    )
                )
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

    private func toolLoopRequiredPayload(
        from payload: InferenceToolCallEvent
    ) -> RealtimeErrorPayload {
        let details = [
            "error_type": ConversationErrorType.failed.rawValue,
            "app_error_code": AppErrorCode.inference(.toolLoopRequired).stableCode,
            "tool_name": payload.toolName,
            "tool_call_id": payload.toolCallID.uuidString
        ]
        let appError = AppError(
            code: .inference(.toolLoopRequired),
            context: nil,
            details: AppErrorDetails(details),
            underlying: nil
        )
        return RealtimeErrorPayload(message: appError.userFacingMessage, details: details)
    }
}
