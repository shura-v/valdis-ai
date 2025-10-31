import Foundation

enum ServerBackedKind: Equatable, Sendable {
    case error
    case conversationCreated
    case conversationUpdated
    case conversationDeleted
    case providerTagsRequest
    case providerTagsResponse
    case llmMessageCreated
    case llmResponseCreated
    case llmResponseCompleted
    case llmResponseFailed
    case llmResponseCancelled
    case custom(String)

    init(rawValue: String) {
        switch rawValue {
        case "error":
            self = .error
        case "conversation.created":
            self = .conversationCreated
        case "conversation.updated":
            self = .conversationUpdated
        case "conversation.deleted":
            self = .conversationDeleted
        case "provider.tags.request":
            self = .providerTagsRequest
        case "provider.tags.response":
            self = .providerTagsResponse
        case "llm.message.created", "conversation.item.added":
            self = .llmMessageCreated
        case "llm.response.created", "conversation.response.created":
            self = .llmResponseCreated
        case "llm.response.completed", "conversation.response.completed":
            self = .llmResponseCompleted
        case "llm.response.failed", "conversation.response.failed":
            self = .llmResponseFailed
        case "llm.response.cancelled", "conversation.response.cancelled":
            self = .llmResponseCancelled
        default:
            self = .custom(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .error:
            return "error"
        case .conversationCreated:
            return "conversation.created"
        case .conversationUpdated:
            return "conversation.updated"
        case .conversationDeleted:
            return "conversation.deleted"
        case .providerTagsRequest:
            return "provider.tags.request"
        case .providerTagsResponse:
            return "provider.tags.response"
        case .llmMessageCreated:
            return "llm.message.created"
        case .llmResponseCreated:
            return "llm.response.created"
        case .llmResponseCompleted:
            return "llm.response.completed"
        case .llmResponseFailed:
            return "llm.response.failed"
        case .llmResponseCancelled:
            return "llm.response.cancelled"
        case let .custom(value):
            return value
        }
    }
}

extension ServerBackedKind: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ServerBackedKind(rawValue: rawValue)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
