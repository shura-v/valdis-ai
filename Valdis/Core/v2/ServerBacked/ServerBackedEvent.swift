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

// MARK: - Shared payload aliases

typealias ServerBackedErrorEvent = RealtimeErrorPayload
typealias ServerBackedProviderTagsResponseEvent = ProviderTagsResponseEvent
typealias ServerBackedConversationCreatedEvent = ConversationCreatedEvent
typealias ServerBackedConversationUpdatedEvent = ConversationUpdatedEvent
typealias ServerBackedConversationDeletedEvent = ConversationDeletedEvent
typealias ServerBackedLLMMessageCreatedEvent = ConversationItemAddedEvent
typealias ServerBackedLLMResponseCreatedEvent = ConversationResponseCreatedEvent
typealias ServerBackedLLMResponseCompletedEvent = ConversationResponseCompletedEvent
typealias ServerBackedLLMResponseFailedEvent = ConversationResponseFailedEvent
typealias ServerBackedLLMResponseCancelledEvent = ConversationResponseCancelledEvent

// MARK: - Convenience accessors for Realtime payloads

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
                created_at: createdAt,
                updated_at: updatedAt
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
            created_at: createdAt,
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
            updated_at: updatedAt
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
        error: ServerBackedErrorEvent,
        updatedAt: Date
    ) {
        self.init(
            conversation_id: conversationID,
            response_id: responseID,
            error: error,
            updated_at: updatedAt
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
            updated_at: updatedAt
        )
    }

    var conversationID: UUID { conversation_id }
    var responseID: UUID { response_id }
    var updatedAt: Date { updated_at }
}

extension ProviderTagsResponseEvent {
    struct Model: Codable, Equatable, Sendable {
        var id: String

        init(id: String) {
            self.id = id
        }
    }

    init(requestID: String, models: [Model]) {
        self.init(
            request_id: requestID,
            data: models.map { TagInfo(id: $0.id) }
        )
    }

    var requestID: String { request_id }

    var models: [Model] {
        data.map { Model(id: $0.id) }
    }
}

extension ServerBackedEvent {
    init(envelope: RealtimeEventEnvelope) {
        switch envelope.type {
        case .error:
            if let event = envelope.decode(ErrorEvent.self) {
                self = .error(event.error)
                return
            }

        case .conversationCreated:
            if let event = envelope.decode(ConversationCreatedEvent.self) {
                self = .conversationCreated(event)
                return
            }

        case .conversationUpdated:
            if let event = envelope.decode(ConversationUpdatedEvent.self) {
                self = .conversationUpdated(event)
                return
            }

        case .conversationDeleted:
            if let event = envelope.decode(ConversationDeletedEvent.self) {
                self = .conversationDeleted(event)
                return
            }

        case .providerTagsResponse:
            if let event = envelope.decode(ProviderTagsResponseEvent.self) {
                self = .providerTagsResponse(event)
                return
            }

        case .conversationItemAdded:
            if let event = envelope.decode(ConversationItemAddedEvent.self) {
                self = .llm(.messageCreated(event))
                return
            }

        case .conversationResponseCreated:
            if let event = envelope.decode(ConversationResponseCreatedEvent.self) {
                self = .llm(.responseCreated(event))
                return
            }

        case .conversationResponseCompleted:
            if let event = envelope.decode(ConversationResponseCompletedEvent.self) {
                self = .llm(.responseCompleted(event))
                return
            }

        case .conversationResponseFailed:
            if let event = envelope.decode(ConversationResponseFailedEvent.self) {
                self = .llm(.responseFailed(event))
                return
            }

        case .conversationResponseCancelled:
            if let event = envelope.decode(ConversationResponseCancelledEvent.self) {
                self = .llm(.responseCancelled(event))
                return
            }

        default:
            break
        }

        self = .unknown(ServerBackedUnknownEvent(kind: envelope.type.rawValue, payload: envelope.payload))
    }
}
