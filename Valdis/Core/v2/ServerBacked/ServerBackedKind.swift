import Foundation

public enum ServerBackedKind: Equatable, Sendable {
    case error
    case providerModelListResponse
    case llmMessageCreated
    case llmResponseCreated
    case llmResponseCompleted
    case llmResponseFailed
    case llmResponseCancelled
    case custom(String)

    public init(rawValue: String) {
        switch rawValue {
        case "error":
            self = .error
        case "provider.model.list.response":
            self = .providerModelListResponse
        case "llm.message.created":
            self = .llmMessageCreated
        case "llm.response.created":
            self = .llmResponseCreated
        case "llm.response.completed":
            self = .llmResponseCompleted
        case "llm.response.failed":
            self = .llmResponseFailed
        case "llm.response.cancelled":
            self = .llmResponseCancelled
        default:
            self = .custom(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .error:
            return "error"
        case .providerModelListResponse:
            return "provider.model.list.response"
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
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ServerBackedKind(rawValue: rawValue)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
