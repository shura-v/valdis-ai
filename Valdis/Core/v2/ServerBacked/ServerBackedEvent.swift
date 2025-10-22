import Foundation

public enum ServerBackedEvent: Equatable, Sendable {
    case error(ServerBackedErrorEvent)
    case providerModelListResponse(ServerBackedProviderModelListResponseEvent)
    case llm(ServerBackedLLMEvent)
    case unknown(ServerBackedUnknownEvent)
}

// MARK: - Error payload

public struct ServerBackedErrorEvent: Codable, Equatable, Sendable {
    public var message: String
    public var details: [String: String]

    public init(message: String, details: [String: String] = [:]) {
        self.message = message
        self.details = details
    }
}

// MARK: - Provider model list response

public struct ServerBackedProviderModelListResponseEvent: Codable, Equatable, Sendable {
    public struct Model: Codable, Equatable, Sendable {
        public var id: String

        public init(id: String) {
            self.id = id
        }
    }

    public var requestID: String
    public var models: [Model]

    public init(requestID: String, models: [Model]) {
        self.requestID = requestID
        self.models = models
    }

    private enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case models = "data"
    }
}

// MARK: - Unknown payload

public struct ServerBackedUnknownEvent: Equatable, Sendable {
    public var kind: String
    public var payload: Data

    public init(kind: String, payload: Data) {
        self.kind = kind
        self.payload = payload
    }
}

// MARK: - LLM events

public enum ServerBackedLLMEvent: Equatable, Sendable {
    case messageCreated(ServerBackedLLMMessageCreatedEvent)
    case responseCreated(ServerBackedLLMResponseCreatedEvent)
    case responseCompleted(ServerBackedLLMResponseCompletedEvent)
    case responseFailed(ServerBackedLLMResponseFailedEvent)
    case responseCancelled(ServerBackedLLMResponseCancelledEvent)
}

public struct ServerBackedLLMMessageCreatedEvent: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var messageID: UUID
    public var seq: Int
    public var role: MessageRole
    public var text: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        conversationID: UUID,
        messageID: UUID,
        seq: Int,
        role: MessageRole,
        text: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.seq = seq
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case seq
        case role
        case text
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct ServerBackedLLMResponseCreatedEvent: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var responseID: UUID
    public var createdAt: Date
    public var model: String

    public init(
        conversationID: UUID,
        responseID: UUID,
        createdAt: Date,
        model: String
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.createdAt = createdAt
        self.model = model
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case responseID = "response_id"
        case createdAt = "created_at"
        case model
    }
}

public struct ServerBackedLLMResponseCompletedEvent: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var responseID: UUID
    public var updatedAt: Date

    public init(conversationID: UUID, responseID: UUID, updatedAt: Date) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case responseID = "response_id"
        case updatedAt = "updated_at"
    }
}

public struct ServerBackedLLMResponseFailedEvent: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var responseID: UUID
    public var error: ServerBackedErrorEvent
    public var updatedAt: Date

    public init(
        conversationID: UUID,
        responseID: UUID,
        error: ServerBackedErrorEvent,
        updatedAt: Date
    ) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.error = error
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case responseID = "response_id"
        case error
        case updatedAt = "updated_at"
    }
}

public struct ServerBackedLLMResponseCancelledEvent: Codable, Equatable, Sendable {
    public var conversationID: UUID
    public var responseID: UUID
    public var updatedAt: Date

    public init(conversationID: UUID, responseID: UUID, updatedAt: Date) {
        self.conversationID = conversationID
        self.responseID = responseID
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case responseID = "response_id"
        case updatedAt = "updated_at"
    }
}
