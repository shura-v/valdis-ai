//
//  RealtimeEvent+ConversationList.swift
//  Valdis
//
//  Created by super on 17.03.2026.
//

import Foundation

struct ConversationListRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationListRequest

    let request_id: UUID
    let payload_limit_bytes: Int

    init(request_id: UUID, payload_limit_bytes: Int = 0) {
        self.request_id = request_id
        self.payload_limit_bytes = payload_limit_bytes
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case payload_limit_bytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.payload_limit_bytes = try container.decodeIfPresent(Int.self, forKey: .payload_limit_bytes) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        if payload_limit_bytes > 0 {
            try container.encode(payload_limit_bytes, forKey: .payload_limit_bytes)
        }
    }
}

struct ConversationListResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationListResponse

    let request_id: UUID
    let conversations: [ConversationDTO]
    let has_more: Bool

    init(
        request_id: UUID,
        conversations: [ConversationDTO],
        has_more: Bool = false
    ) {
        self.request_id = request_id
        self.conversations = conversations
        self.has_more = has_more
    }

    private enum CodingKeys: String, CodingKey {
        case request_id
        case conversations
        case has_more
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.request_id = try container.decode(UUID.self, forKey: .request_id)
        self.conversations = try container.decode([ConversationDTO].self, forKey: .conversations)
        self.has_more = try container.decodeIfPresent(Bool.self, forKey: .has_more) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request_id, forKey: .request_id)
        try container.encode(conversations, forKey: .conversations)
        if has_more {
            try container.encode(has_more, forKey: .has_more)
        }
    }
}
