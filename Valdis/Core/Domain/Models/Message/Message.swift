//
//  Message.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
@preconcurrency import SwiftData

public enum MessageOrigin: String, Codable, CaseIterable, Sendable {
    case text
    case stt
}

@Model
public final class Message {
    /// Stable app-level ID (distinct from SwiftData's internal ID)
    public var id: UUID = IdGenerator.null

    /// Foreign key → Conversation.id
    public var conversationId: UUID = IdGenerator.null

    /// Server-assigned role flag (user = 0, assistant = 1) used as a tiebreaker when timestamps match.
    public var seq: Int = 0

    /// Soft-deletion flag propagated from sync.
    public var isDeleted: Bool = false

    /// Backing storage for MessageRole
    public var roleRaw: String = MessageRole.user.rawValue
    /// "user" | "assistant" | "system"
    public var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    /// Backing storage for MessageOrigin
    public var originRaw: String = MessageOrigin.text.rawValue
    public var origin: MessageOrigin {
        get { MessageOrigin(rawValue: originRaw) ?? .text }
        set { originRaw = newValue.rawValue }
    }

    /// Message content (streamed into during generation)
    public var text: String = ""
    public var metadataJSON: Data = Data()

    /// Creation timestamp (UTC)
    public var createdAt: Date = Date()

    /// Last update timestamp (UTC)
    public var updatedAt: Date = Date()

    public init(
        id: UUID = UUID(),
        conversationId: UUID,
        seq: Int = 0,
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
        self.roleRaw = role.rawValue
        self.originRaw = origin.rawValue
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Sendable snapshot for cross-actor use

public struct MessageSnapshot: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    public let conversationId: UUID
    public let seq: Int
    public let isDeleted: Bool
    public let role: MessageRole
    public let origin: MessageOrigin
    public let text: String
    public let createdAt: Date
    public let updatedAt: Date

    public init(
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

public extension Message {
    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: self.id,
            conversationId: self.conversationId,
            seq: self.seq,
            isDeleted: self.isDeleted,
            role: self.role,
            origin: self.origin,
            text: self.text,
            createdAt: self.createdAt,
            updatedAt: self.updatedAt
        )
    }
}

public extension MessageSnapshot {
    func toModel() -> Message {
        Message(
            id: id,
            conversationId: conversationId,
            seq: seq,
            isDeleted: isDeleted,
            role: role,
            origin: origin,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
