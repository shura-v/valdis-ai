import Foundation

enum InferenceEvent: Equatable, Sendable {
    case completed(
        message: ConversationItemAddedEvent,
        completion: ConversationResponseCompletedEvent
    )
    case failed(ConversationResponseFailedEvent)
    case cancelled(ConversationResponseCancelledEvent)

    init(result: LlmResponseResult) {
        switch result {
        case let .completed(message, completion):
            self = .completed(message: message, completion: completion)
        case let .failed(payload):
            self = .failed(payload)
        case let .cancelled(payload):
            self = .cancelled(payload)
        }
    }

    var result: LlmResponseResult {
        switch self {
        case let .completed(message, completion):
            return .completed(message: message, completion: completion)
        case let .failed(payload):
            return .failed(payload)
        case let .cancelled(payload):
            return .cancelled(payload)
        }
    }
}
