//
//  RealtimeEvent+History.swift
//  Valdis
//
//  Created by super on 17.03.2026.
//

import Foundation

struct ConversationHistoryRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryRequest

    let request_id: UUID
    let conversation_id: UUID
    let since_seq: Int?
}

struct HistorySyncRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.historySyncRequest

    let request_id: UUID
    let conversation_id: UUID
    let cursor: HistorySyncCursor
    let messages: [MessageSnapshot]
    let conversation: ConversationSnapshot?
    let payload_limit_bytes: Int

    init(
        request_id: UUID,
        conversation_id: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        conversation: ConversationSnapshot?,
        payload_limit_bytes: Int = 0
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.cursor = cursor
        self.messages = messages
        self.conversation = conversation
        self.payload_limit_bytes = payload_limit_bytes
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case cursor
        case messages
        case conversation
        case payload_limit_bytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.cursor = try container.decode(HistorySyncCursor.self, forKey: .cursor)
        self.messages = try container.decode([MessageSnapshot].self, forKey: .messages)
        self.conversation = try container.decodeIfPresent(ConversationSnapshot.self, forKey: .conversation)
        self.payload_limit_bytes = try container.decodeIfPresent(Int.self, forKey: .payload_limit_bytes) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(cursor, forKey: .cursor)
        try container.encode(messages, forKey: .messages)
        try container.encodeIfPresent(conversation, forKey: .conversation)
        if payload_limit_bytes > 0 {
            try container.encode(payload_limit_bytes, forKey: .payload_limit_bytes)
        }
    }
}


struct HistorySyncResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.historySyncResponse

    let request_id: UUID
    let conversation_id: UUID
    let cursor: HistorySyncCursor
    let messages: [MessageSnapshot]
    let has_more: Bool

    init(
        request_id: UUID,
        conversation_id: UUID,
        cursor: HistorySyncCursor,
        messages: [MessageSnapshot],
        has_more: Bool = false
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.cursor = cursor
        self.messages = messages
        self.has_more = has_more
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversation_id
        case cursor
        case messages
        case has_more
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversation_id = try container.decode(UUID.self, forKey: .conversation_id)
        self.cursor = try container.decode(HistorySyncCursor.self, forKey: .cursor)
        self.messages = try container.decode([MessageSnapshot].self, forKey: .messages)
        self.has_more = try container.decodeIfPresent(Bool.self, forKey: .has_more) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversation_id, forKey: .conversation_id)
        try container.encode(cursor, forKey: .cursor)
        try container.encode(messages, forKey: .messages)
        if has_more {
            try container.encode(has_more, forKey: .has_more)
        }
    }
}


struct ConversationHistoryResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationHistoryResponse

    let request_id: UUID
    let conversation_id: UUID
    let messages: [MessageDTO]
}

