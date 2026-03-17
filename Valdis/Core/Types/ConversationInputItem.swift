//
//  ConversationInputItem.swift
//  Valdis
//
//  Created by super on 17.03.2026.
//

import Foundation

struct ConversationInputItem: Codable, Equatable, Sendable {
    let text: String
    let id: UUID
    let kind: MessageKind
    let attachmentIDs: [UUID]

    init(
        text: String,
        id: UUID,
        kind: MessageKind = .chat,
        attachmentIDs: [UUID] = []
    ) {
        self.text = text
        self.id = id
        self.kind = kind
        self.attachmentIDs = attachmentIDs
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case id
        case kind
        case attachmentIDs = "attachment_ids"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.kind = try container.decodeIfPresent(MessageKind.self, forKey: .kind) ?? .chat
        self.attachmentIDs = try container.decodeIfPresent([UUID].self, forKey: .attachmentIDs) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(attachmentIDs, forKey: .attachmentIDs)
    }
}
