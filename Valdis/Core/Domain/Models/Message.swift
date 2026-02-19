//
//  Message.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

enum MessageOrigin: String, Codable, CaseIterable, Sendable {
    case text
    case stt
}

enum MessageKind: String, Codable, CaseIterable, Sendable {
    case chat
    case summaryCheckpoint
}

enum MessageRole: String, Codable, CaseIterable, Sendable {
    case user
    case assistant
}

/// Stable tie-breaker when two messages share the same `createdAt`.
enum MessageTimelineSequence: Int, Codable, CaseIterable, Sendable {
    case user = 0
    case assistant = 1
}

@Model
final class Message {
    /// Stable app-level ID (distinct from SwiftData's internal ID)public
    var id: UUID = IdGenerator.null

    /// Foreign key → Conversation.id
    var conversationId: UUID = IdGenerator.null

    /// Server-assigned sequence used as a tiebreaker when timestamps match.
    var seq: Int = 0
    var timelineSequence: MessageTimelineSequence {
        get { MessageTimelineSequence(rawValue: seq) ?? .user }
        set { seq = newValue.rawValue }
    }

    /// Soft-deletion flag propagated from sync.
    var isSoftDeleted: Bool = false

    /// Backing storage for MessageRole
    var roleRaw: String = MessageRole.user.rawValue
    /// "user" | "assistant" | "system"
    var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    /// Backing storage for MessageKind
    var kindRaw: String = MessageKind.chat.rawValue
    var kind: MessageKind {
        get { MessageKind(rawValue: kindRaw) ?? .chat }
        set { kindRaw = newValue.rawValue }
    }

    /// Backing storage for MessageOrigin
    var originRaw: String = MessageOrigin.text.rawValue
    var origin: MessageOrigin {
        get { MessageOrigin(rawValue: originRaw) ?? .text }
        set { originRaw = newValue.rawValue }
    }

    /// Message content (streamed into during generation)
    var text: String = ""
    var attachmentIDsJSON: Data = Data()
    var metadataJSON: Data = Data()

    var attachmentIDs: [UUID] {
        get {
            guard attachmentIDsJSON.isEmpty == false else { return [] }
            return (try? JSONDecoder().decode([UUID].self, from: attachmentIDsJSON)) ?? []
        }
        set {
            attachmentIDsJSON = (try? JSONEncoder().encode(newValue)) ?? Data()
        }
    }

    /// Creation timestamp (UTC)
    var createdAt: Date = Date()

    /// Last update timestamp (UTC)
    var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        conversationId: UUID,
        seq: Int = 0,
        isSoftDeleted: Bool = false,
        role: MessageRole,
        kind: MessageKind = .chat,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        attachmentIDs: [UUID] = []
    ) {
        self.id = id
        self.conversationId = conversationId
        self.seq = seq
        self.isSoftDeleted = isSoftDeleted
        self.roleRaw = role.rawValue
        self.kindRaw = kind.rawValue
        self.originRaw = origin.rawValue
        self.text = text
        self.attachmentIDs = attachmentIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Sendable snapshot for cross-actor use

struct MessageSnapshot: Sendable, Identifiable, Equatable, Codable {
    let id: UUID
    let conversationId: UUID
    let seq: Int
    var timelineSequence: MessageTimelineSequence {
        MessageTimelineSequence(rawValue: seq) ?? .user
    }
    let isDeleted: Bool
    let role: MessageRole
    let kind: MessageKind
    let origin: MessageOrigin
    let text: String
    let createdAt: Date
    let updatedAt: Date
    let attachmentIDs: [UUID]

    init(
        id: UUID,
        conversationId: UUID,
        seq: Int,
        isDeleted: Bool = false,
        role: MessageRole,
        kind: MessageKind = .chat,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        attachmentIDs: [UUID] = []
    ) {
        self.id = id
        self.conversationId = conversationId
        self.seq = seq
        self.isDeleted = isDeleted
        self.role = role
        self.kind = kind
        self.origin = origin
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.attachmentIDs = attachmentIDs
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case conversationId
        case seq
        case isDeleted
        case role
        case kind
        case origin
        case text
        case attachmentIDs
        case createdAt
        case updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.conversationId = try container.decode(UUID.self, forKey: .conversationId)
        self.seq = try container.decode(Int.self, forKey: .seq)
        self.isDeleted = try container.decode(Bool.self, forKey: .isDeleted)
        self.role = try container.decode(MessageRole.self, forKey: .role)
        self.kind = try container.decodeIfPresent(MessageKind.self, forKey: .kind) ?? .chat
        self.origin = try container.decodeIfPresent(MessageOrigin.self, forKey: .origin) ?? .text
        self.text = try container.decode(String.self, forKey: .text)
        self.attachmentIDs = try container.decodeIfPresent([UUID].self, forKey: .attachmentIDs) ?? []
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(conversationId, forKey: .conversationId)
        try container.encode(seq, forKey: .seq)
        try container.encode(isDeleted, forKey: .isDeleted)
        try container.encode(role, forKey: .role)
        try container.encode(kind, forKey: .kind)
        try container.encode(origin, forKey: .origin)
        try container.encode(text, forKey: .text)
        try container.encode(attachmentIDs, forKey: .attachmentIDs)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

extension Message {
    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: self.id,
            conversationId: self.conversationId,
            seq: self.seq,
            isDeleted: self.isSoftDeleted,
            role: self.role,
            kind: self.kind,
            origin: self.origin,
            text: self.text,
            createdAt: self.createdAt,
            updatedAt: self.updatedAt,
            attachmentIDs: self.attachmentIDs
        )
    }
}

extension MessageSnapshot {
    func toModel() -> Message {
        Message(
            id: id,
            conversationId: conversationId,
            seq: seq,
            isSoftDeleted: isDeleted,
            role: role,
            kind: kind,
            origin: origin,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt,
            attachmentIDs: attachmentIDs
        )
    }
}
