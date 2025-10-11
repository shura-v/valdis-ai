//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case messageSend = "message.send"
    case conversationHistoryRequest = "conversation.history.request"
    case responseCancel = "response.cancel"
    case sessionUpdate = "session.update"
    case conversationsListRequest = "conversations.list.request"
    case conversationRenameRequest = "conversation.rename.request"
    case conversationDeleteRequest = "conversation.delete.request"
    case setupProviderProbeRequest = "setup.provider.probe.request"
    case modelsListRequest = "models.list.request"

    // outbound (server → client)
    case error = "error"

    case responseError = "response.error"
    case conversationCreated = "conversation.created"
    case conversationUpdated = "conversation.updated"
    case conversationDeleted = "conversation.deleted"
    case conversationsListResult = "conversations.list.result"
    case conversationHistoryResult = "conversation.history.result"
    case messageCreated = "message.created"
    case messageUpdated = "message.updated"
    case responseOutputText = "response.output_text"
    case responseCompleted = "response.completed"
    case responseCancelled = "response.cancelled"
    case responseStarted = "response.started"
    case setupProviderProbeResult = "setup.provider.probe.result"
    case modelsListResult = "models.list.result"
}

struct RealtimeErrorPayload: Codable, Equatable, Sendable {
    let message: String
    let details: [String: String]

    init(message: String, details: [String: String] = [:]) {
        self.message = message
        self.details = details
    }

    func humanMessage() -> String {
        let base = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = base.isEmpty ? "Unexpected error" : base
        let sentence = head.hasSuffix(".") ? head : head + "."

        guard details.isEmpty == false else { return sentence }

        let kv = details.keys.sorted().map { key in
            let value = details[key]?.isEmpty == false ? details[key] : "-"
            return "\(key): \(value ?? "-")"
        }.joined(separator: ", ")

        return "\(sentence) (\(kv))"
    }
}

struct ErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.error
    let error: RealtimeErrorPayload
}

protocol RealtimeEvent: Codable {
    static var eventType: RealtimeEventType { get }
    static func fromJSON(_ data: Data) throws -> Self
    func toJSON() throws -> Data
}

extension RealtimeEvent {
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = f.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(string)"
            )
        }
        return d
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        e.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(f.string(from: date))
        }
        return e
    }

    static func fromJSON(_ data: Data) throws -> Self {
        try decoder.decode(Self.self, from: data)
    }

    func toJSON() throws -> Data {
        try Self.encoder.encode(self)
    }
}

// MARK: - Inbound Events (client → server)

struct MessageSendEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.messageSend

    let conversation_id: UUID?
    let message_id: UUID
    let assistant_message_id: UUID
    let response_id: String
    let text: String
}

struct ResponseCancelEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCancel

    let response_id: String
}

struct SessionUpdateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.sessionUpdate

    let conversation_id: UUID?
    let after_message_id: UUID?
}

struct ConversationsListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationsListRequest

    let request_id: UUID
}

struct ConversationRenameRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationRenameRequest

    let conversation_id: UUID
    let title: String?
}

struct ConversationDeleteRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationDeleteRequest

    let conversation_id: UUID
}

struct ConversationHistoryRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryRequest

    let request_id: UUID
    let conversation_id: UUID
    let from_message_id: UUID?
}

// MARK: - Outbound Events (server → client)

struct ResponseErrorEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseError

    let response_id: String
    let error: RealtimeErrorPayload
}

struct ConversationCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationCreated

    let conversation_id: UUID
    let conversation: ConversationDTO?
}

struct ConversationUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationUpdated

    let conversation_id: UUID
    let conversation: ConversationDTO
}

struct ConversationDeletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationDeleted

    let conversation_id: UUID
}

struct ConversationsListResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationsListResult

    let request_id: UUID
    let conversations: [ConversationDTO]
}

struct ConversationHistoryResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryResult

    let request_id: UUID
    let conversation_id: UUID
    let messages: [MessageDTO]
}

struct MessageCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.messageCreated

    let conversation_id: UUID
    let message: MessageDTO
}

struct MessageUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.messageUpdated

    let conversation_id: UUID
    let message: MessageDTO
}

struct ResponseOutputTextEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseOutputText

    let response_id: String
    let text: String
}

struct ResponseCompletedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCompleted

    let response_id: String
}

struct ResponseCancelledEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseCancelled

    let response_id: String
}

struct ResponseStartedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.responseStarted

    let response_id: String
    let conversation_id: UUID
    let assistant_message_id: UUID
}

struct SetupProviderProbeRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.setupProviderProbeRequest

    let request_id: String
    let provider_kind: String
    let baseURL: String
    let bearer: String
    let keychain_ref: String
    let connection_type: String
}

struct SetupProviderProbeResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.setupProviderProbeResult

    let request_id: String
    let provider_kind: String
    let ok: Bool
}

struct ModelsListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.modelsListRequest

    let request_id: String
}

struct ModelsListResultEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.modelsListResult

    let request_id: String
    let data: [ModelInfo]
}

struct ModelInfo: Codable {
    let id: String
}

struct MessageDTO: Codable, Equatable {
    let id: UUID
    let conversation_id: UUID
    let role: MessageRole
    let text: String
    let state: MessageState
    let created_at: Date
    let updated_at: Date
    let error: MessageError?

    init(
        id: UUID,
        conversation_id: UUID,
        role: MessageRole,
        text: String,
        state: MessageState,
        created_at: Date,
        updated_at: Date,
        error: MessageError?
    ) {
        self.id = id
        self.conversation_id = conversation_id
        self.role = role
        self.text = text
        self.state = state
        self.created_at = created_at
        self.updated_at = updated_at
        self.error = error
    }

    init(snapshot: MessageSnapshot) {
        self.init(
            id: snapshot.id,
            conversation_id: snapshot.conversationId,
            role: snapshot.role,
            text: snapshot.text,
            state: snapshot.state,
            created_at: snapshot.createdAt,
            updated_at: snapshot.updatedAt,
            error: snapshot.error
        )
    }

    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: id,
            conversationId: conversation_id,
            role: role,
            text: text,
            state: state,
            createdAt: created_at,
            updatedAt: updated_at,
            error: error
        )
    }
}

struct ConversationDTO: Codable, Equatable {
    let id: UUID
    let title: String?
    let created_at: Date
    let last_activity_at: Date

    init(
        id: UUID,
        title: String?,
        created_at: Date,
        last_activity_at: Date
    ) {
        self.id = id
        self.title = title
        self.created_at = created_at
        self.last_activity_at = last_activity_at
    }

    init(snapshot: ConversationSnapshot) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            created_at: snapshot.createdAt,
            last_activity_at: snapshot.lastActivityAt
        )
    }
}

