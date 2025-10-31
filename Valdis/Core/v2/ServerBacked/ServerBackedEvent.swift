import Foundation

enum ServerBackedEvent: Equatable, Sendable {
    case error(ServerBackedErrorEvent)
    case conversationCreated(ServerBackedConversationCreatedEvent)
    case conversationUpdated(ServerBackedConversationUpdatedEvent)
    case conversationDeleted(ServerBackedConversationDeletedEvent)
    case providerTagsResponse(ServerBackedProviderTagsResponseEvent)
    case llm(ServerBackedLLMEvent)
    case command(RealtimeEventEnvelope)
    case unknown(ServerBackedUnknownEvent)
}

// MARK: - Error payload

struct ServerBackedErrorEvent: Codable, Equatable, Sendable {
    var message: String
    var details: [String: String]

    init(message: String, details: [String: String] = [:]) {
        self.message = message
        self.details = details
    }

    private enum CodingKeys: String, CodingKey {
        case message
        case details
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if container.contains(.error) {
            let nested = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .error)
            message = try nested.decode(String.self, forKey: .message)
            details = try nested.decodeIfPresent([String: String].self, forKey: .details) ?? [:]
        } else {
            message = try container.decode(String.self, forKey: .message)
            details = try container.decodeIfPresent([String: String].self, forKey: .details) ?? [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var nested = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .error)
        try nested.encode(message, forKey: .message)
        if details.isEmpty == false {
            try nested.encode(details, forKey: .details)
        }
    }
}

// MARK: - Provider model list response

struct ServerBackedProviderTagsResponseEvent: Codable, Equatable, Sendable {
    struct Model: Codable, Equatable, Sendable {
        var id: String

        init(id: String) {
            self.id = id
        }
    }

    var requestID: String
    var models: [Model]

    init(requestID: String, models: [Model]) {
        self.requestID = requestID
        self.models = models
    }

    private enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case models = "data"
    }
}

// MARK: - Conversation events

struct ServerBackedConversationCreatedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var conversation: ConversationDTO?

    init(conversationID: UUID, conversation: ConversationDTO?) {
        self.conversationID = conversationID
        self.conversation = conversation
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case conversation
    }
}

struct ServerBackedConversationUpdatedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var conversation: ConversationDTO

    init(conversationID: UUID, conversation: ConversationDTO) {
        self.conversationID = conversationID
        self.conversation = conversation
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case conversation
    }
}

struct ServerBackedConversationDeletedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID

    init(conversationID: UUID) {
        self.conversationID = conversationID
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
    }
}

// MARK: - Unknown payload

struct ServerBackedUnknownEvent: Equatable, Sendable {
    var kind: String
    var payload: Data

    init(kind: String, payload: Data) {
        self.kind = kind
        self.payload = payload
    }
}

// MARK: - LLM events

enum ServerBackedLLMEvent: Equatable, Sendable {
    case messageCreated(ServerBackedLLMMessageCreatedEvent)
    case responseCreated(ServerBackedLLMResponseCreatedEvent)
    case responseCompleted(ServerBackedLLMResponseCompletedEvent)
    case responseFailed(ServerBackedLLMResponseFailedEvent)
    case responseCancelled(ServerBackedLLMResponseCancelledEvent)
}

struct ServerBackedLLMMessageCreatedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var messageID: UUID
    var seq: Int
    var role: MessageRole
    var text: String
    var createdAt: Date
    var updatedAt: Date
    var isDeleted: Bool

    init(
        conversationID: UUID,
        messageID: UUID,
        seq: Int,
        role: MessageRole,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.seq = seq
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case seq
        case role
        case text
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case isDeleted = "is_deleted"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        conversationID = try container.decode(UUID.self, forKey: .conversationID)
        messageID = try container.decode(UUID.self, forKey: .messageID)
        seq = try container.decode(Int.self, forKey: .seq)
        role = try container.decode(MessageRole.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        isDeleted = try container.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(conversationID, forKey: .conversationID)
        try container.encode(messageID, forKey: .messageID)
        try container.encode(seq, forKey: .seq)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(isDeleted, forKey: .isDeleted)
    }
}

struct ServerBackedLLMResponseCreatedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var createdAt: Date
    var model: String

    init(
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

struct ServerBackedLLMResponseCompletedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var updatedAt: Date

    init(conversationID: UUID, responseID: UUID, updatedAt: Date) {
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

struct ServerBackedLLMResponseFailedEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var error: ServerBackedErrorEvent
    var updatedAt: Date

    init(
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

struct ServerBackedLLMResponseCancelledEvent: Codable, Equatable, Sendable {
    var conversationID: UUID
    var responseID: UUID
    var updatedAt: Date

    init(conversationID: UUID, responseID: UUID, updatedAt: Date) {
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
