//
//  RealtimeEventType.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//
import Foundation

enum RealtimeEventType: String, Codable {
    // inbound (client → server)
    case conversationCreate = "conversation.create"
    case providerResponseCreate = "provider.response.create"
    case conversationHistoryRequest = "conversation.history.request"
    case conversationSubscribe = "conversation.subscribe"
    case conversationListRequest = "conversation.list.request"
    case conversationRenameRequest = "conversation.rename.request"
    case conversationDeleteRequest = "conversation.delete.request"
    case providerProbeRequest = "provider.probe.request"
    case providerModelListRequest = "provider.model.list.request"

    // outbound (server → client)
    case error = "error"

    case providerResponseCreated = "provider.response.created"
    case conversationCreated = "conversation.created"
    case conversationUpdated = "conversation.updated"
    case conversationDeleted = "conversation.deleted"
    case conversationListResponse = "conversation.list.response"
    case conversationHistoryResponse = "conversation.history.response"
    case conversationMessageCreated = "conversation.message.created"
    case conversationMessageIgnored = "conversation.message.ignored"
    case conversationMessageUpdated = "conversation.message.updated"
    case providerProbeResponse = "provider.probe.response"
    case providerModelListResponse = "provider.model.list.response"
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

struct ConversationCreateEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationCreate

    let conversation_id: UUID
}

struct ProviderResponseCreateEvent: RealtimeEvent {
    struct Message: Codable, Equatable {
        let text: String
        let id: UUID
    }

    static let eventType = RealtimeEventType.providerResponseCreate

    let conversation_id: UUID
    let messages: [Message]
    let model: String
    let params: LLMParams?
}

struct ConversationSubscribeEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationSubscribe

    let conversation_id: UUID?
    let after_seq: Int?
}

struct ConversationListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationListRequest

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
    let since_seq: Int?
}

// MARK: - Outbound Events (server → client)

struct ConversationCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationCreated

    let conversation_id: UUID
    let conversation: ConversationDTO?
}

struct ProviderResponseCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerResponseCreated

    let response_id: String
    let conversation_id: UUID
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

struct ConversationListResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationListResponse

    let request_id: UUID
    let conversations: [ConversationDTO]
}

struct ConversationHistoryResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryResponse

    let request_id: UUID
    let conversation_id: UUID
    let messages: [MessageDTO]
}

struct ConversationMessageCreatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationMessageCreated

    let conversation_id: UUID
    let message: MessageDTO
}

struct ConversationMessageIgnoredEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationMessageIgnored

    let message_id: UUID
}

struct ConversationMessageUpdatedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationMessageUpdated

    let conversation_id: UUID
    let message: MessageDTO
}

struct ProviderProbeRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerProbeRequest

    let request_id: String
    let provider_kind: String
    let baseURL: String
    let bearer: String
    let keychain_ref: String
    let connection_type: String
}

struct ProviderProbeResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerProbeResponse

    let request_id: String
    let provider_kind: String
    let ok: Bool
}

struct ProviderModelListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerModelListRequest

    let request_id: String
}

struct ProviderModelListResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerModelListResponse

    let request_id: String
    let data: [ModelInfo]
}

struct ModelInfo: Codable {
    let id: String
}

struct MessageDTO: Codable, Equatable {
    let id: UUID
    let conversation_id: UUID
    let seq: Int
    let role: MessageRole
    let text: String
    let created_at: Date
    let updated_at: Date

    init(
        id: UUID,
        conversation_id: UUID,
        seq: Int,
        role: MessageRole,
        text: String,
        created_at: Date,
        updated_at: Date
    ) {
        self.id = id
        self.conversation_id = conversation_id
        self.seq = seq
        self.role = role
        self.text = text
        self.created_at = created_at
        self.updated_at = updated_at
    }

    init(snapshot: MessageSnapshot) {
        self.init(
            id: snapshot.id,
            conversation_id: snapshot.conversationId,
            seq: snapshot.seq,
            role: snapshot.role,
            text: snapshot.text,
            created_at: snapshot.createdAt,
            updated_at: snapshot.updatedAt
        )
    }

    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: id,
            conversationId: conversation_id,
            seq: seq,
            role: role,
            text: text,
            createdAt: created_at,
            updatedAt: updated_at
        )
    }
}

struct ConversationDTO: Codable, Equatable {
    let id: UUID
    let title: String?
    let created_at: Date
    let last_activity_at: Date
    let state: ConversationState

    init(
        id: UUID,
        title: String?,
        created_at: Date,
        last_activity_at: Date,
        state: ConversationState
    ) {
        self.id = id
        self.title = title
        self.created_at = created_at
        self.last_activity_at = last_activity_at
        self.state = state
    }

    init(snapshot: ConversationSnapshot) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            created_at: snapshot.createdAt,
            last_activity_at: snapshot.lastActivityAt,
            state: snapshot.state
        )
    }
}

