@testable import Valdis

enum LlmResponseResult: Equatable, Sendable {
    case completed(
        message: ConversationItemAddedEvent,
        completion: ConversationResponseCompletedEvent
    )
    case failed(ConversationResponseFailedEvent)
    case cancelled(ConversationResponseCancelledEvent)

    var inferenceEvent: InferenceEvent {
        switch self {
        case let .completed(message, completion):
            return .completed(message: message, completion: completion)
        case let .failed(payload):
            return .failed(payload)
        case let .cancelled(payload):
            return .cancelled(payload)
        }
    }

    func stream() -> AsyncStream<InferenceEvent> {
        AsyncStream { continuation in
            continuation.yield(inferenceEvent)
            continuation.finish()
        }
    }

    static func collect(from events: AsyncStream<InferenceEvent>) async -> Self? {
        for await event in events {
            switch event {
            case let .completed(message, completion):
                return .completed(message: message, completion: completion)
            case let .failed(payload):
                return .failed(payload)
            case let .cancelled(payload):
                return .cancelled(payload)
            case .textDelta, .toolCall:
                continue
            }
        }
        return nil
    }
}
