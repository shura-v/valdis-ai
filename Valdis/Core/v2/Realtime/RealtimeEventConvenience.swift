import Foundation

private enum ISO8601DateNormalizer {
    static func normalized(_ date: Date) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let string = formatter.string(from: date)
        return formatter.date(from: string) ?? date
    }
}

// MARK: - Conversation Events

extension ConversationCreatedEvent {
    init(conversationID: UUID, conversation: ConversationDTO?) {
        self.init(conversation_id: conversationID, conversation: conversation)
    }

    var conversationID: UUID { conversation_id }
}

extension ConversationUpdatedEvent {
    init(conversationID: UUID, conversation: ConversationDTO) {
        self.init(conversation_id: conversationID, conversation: conversation)
    }

    var conversationID: UUID { conversation_id }
}

extension ConversationDeletedEvent {
    init(conversationID: UUID) {
        self.init(conversation_id: conversationID)
    }

    var conversationID: UUID { conversation_id }
}

extension ConversationItemAddedEvent {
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
        self.init(
            conversation_id: conversationID,
            message: MessageDTO(
                id: messageID,
                conversation_id: conversationID,
                seq: seq,
                is_deleted: isDeleted,
                role: role,
                text: text,
                created_at: ISO8601DateNormalizer.normalized(createdAt),
                updated_at: ISO8601DateNormalizer.normalized(updatedAt)
            )
        )
    }

    var conversationID: UUID { conversation_id }
    var messageID: UUID { message.id }
    var seq: Int { message.seq }
    var role: MessageRole { message.role }
    var text: String { message.text }
    var createdAt: Date { message.created_at }
    var updatedAt: Date { message.updated_at }
    var isDeleted: Bool { message.is_deleted }
}

extension ConversationItemUpdatedEvent {
    var conversationID: UUID { conversation_id }
    var messageID: UUID { message.id }
    var seq: Int { message.seq }
    var role: MessageRole { message.role }
    var text: String { message.text }
    var createdAt: Date { message.created_at }
    var updatedAt: Date { message.updated_at }
    var isDeleted: Bool { message.is_deleted }
}

extension ConversationResponseCreatedEvent {
    init(
        conversationID: UUID,
        responseID: UUID,
        createdAt: Date,
        model: String
    ) {
        self.init(
            conversation_id: conversationID,
            response_id: responseID,
            created_at: ISO8601DateNormalizer.normalized(createdAt),
            model: model
        )
    }

    var conversationID: UUID { conversation_id }
    var responseID: UUID { response_id }
    var createdAt: Date { created_at }
    var modelID: String { model }
}

extension ConversationResponseCompletedEvent {
    init(conversationID: UUID, responseID: UUID, updatedAt: Date) {
        self.init(
            conversation_id: conversationID,
            response_id: responseID,
            updated_at: ISO8601DateNormalizer.normalized(updatedAt)
        )
    }

    var conversationID: UUID { conversation_id }
    var responseID: UUID { response_id }
    var updatedAt: Date { updated_at }
}

extension ConversationResponseFailedEvent {
    init(
        conversationID: UUID,
        responseID: UUID,
        error: RealtimeErrorPayload,
        updatedAt: Date
    ) {
        self.init(
            conversation_id: conversationID,
            response_id: responseID,
            error: error,
            updated_at: ISO8601DateNormalizer.normalized(updatedAt)
        )
    }

    var conversationID: UUID { conversation_id }
    var responseID: UUID { response_id }
    var updatedAt: Date { updated_at }
}

extension ConversationResponseCancelledEvent {
    init(conversationID: UUID, responseID: UUID, updatedAt: Date) {
        self.init(
            conversation_id: conversationID,
            response_id: responseID,
            updated_at: ISO8601DateNormalizer.normalized(updatedAt)
        )
    }

    var conversationID: UUID { conversation_id }
    var responseID: UUID { response_id }
    var updatedAt: Date { updated_at }
}

// MARK: - Provider Responses

extension ProviderTagsResponseEvent {
    struct Model: Codable, Equatable, Sendable {
        public var id: String

        public init(id: String) {
            self.id = id
        }
    }

    init(requestID: String, models: [Model], error: String? = nil) {
        self.init(
            request_id: requestID,
            data: models.map { TagInfo(id: $0.id) },
            error: error
        )
    }

    var requestID: String { request_id }

    var models: [Model] {
        data.map { Model(id: $0.id) }
    }

    var warningMessage: String? { error }
}
