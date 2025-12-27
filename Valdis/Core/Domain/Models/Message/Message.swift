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

@Model
final class Message {
    /// Stable app-level ID (distinct from SwiftData's internal ID)public
    var id: UUID = IdGenerator.null

    /// Foreign key → Conversation.id
    var conversationId: UUID = IdGenerator.null

    /// Server-assigned role flag (user = 0, assistant = 1) used as a tiebreaker when timestamps match.
    var seq: Int = 0

    /// Soft-deletion flag propagated from sync.
    var isSoftDeleted: Bool = false

    /// Backing storage for MessageRole
    var roleRaw: String = MessageRole.user.rawValue
    /// "user" | "assistant" | "system"
    var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    /// Backing storage for MessageOrigin
    var originRaw: String = MessageOrigin.text.rawValue
    var origin: MessageOrigin {
        get { MessageOrigin(rawValue: originRaw) ?? .text }
        set { originRaw = newValue.rawValue }
    }

    /// Message content (streamed into during generation)
    var text: String = ""
    var metadataJSON: Data = Data()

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
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.conversationId = conversationId
        self.seq = seq
        self.isSoftDeleted = isSoftDeleted
        self.roleRaw = role.rawValue
        self.originRaw = origin.rawValue
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Sendable snapshot for cross-actor use

struct MessageSnapshot: Sendable, Identifiable, Equatable, Codable {
    let id: UUID
    let conversationId: UUID
    let seq: Int
    let isDeleted: Bool
    let role: MessageRole
    let origin: MessageOrigin
    let text: String
    let createdAt: Date
    let updatedAt: Date

    init(
        id: UUID,
        conversationId: UUID,
        seq: Int,
        isDeleted: Bool = false,
        role: MessageRole,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.conversationId = conversationId
        self.seq = seq
        self.isDeleted = isDeleted
        self.role = role
        self.origin = origin
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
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
            origin: self.origin,
            text: self.text,
            createdAt: self.createdAt,
            updatedAt: self.updatedAt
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
            origin: origin,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
