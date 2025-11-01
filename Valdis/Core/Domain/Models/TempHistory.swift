//
//  TempHistory.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-09.
//

import Foundation
import SwiftData

enum TempPromotionError: Error, Equatable {
    case identifierMismatch(expected: UUID, actual: UUID)
}

@Model
public final class TempConversation {
    public var id: UUID = IdGenerator.null
    public var title: String? = nil
    public var createdAt: Date = Date()
    public var lastActivityAt: Date = Date()

    public init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
    }
}

@Model
public final class TempMessage {
    public var id: UUID = IdGenerator.null
    public var conversationId: UUID = IdGenerator.null
    public var roleRaw: String = MessageRole.user.rawValue
    public var text: String = ""
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var isAcknowledged: Bool = false

    public var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    public init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: MessageRole,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isAcknowledged: Bool = false
    ) {
        self.id = id
        self.conversationId = conversationId
        self.roleRaw = role.rawValue
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isAcknowledged = isAcknowledged
    }
}

public struct TempConversationSnapshot: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let title: String?
    public let createdAt: Date
    public let lastActivityAt: Date

    public init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
    }
}

public struct TempMessageSnapshot: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let conversationId: UUID
    public let role: MessageRole
    public let text: String
    public let createdAt: Date
    public let updatedAt: Date
    public let isAcknowledged: Bool

    public init(
        id: UUID,
        conversationId: UUID,
        role: MessageRole,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isAcknowledged: Bool = false
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isAcknowledged = isAcknowledged
    }
}

public extension TempConversation {
    func toSnapshot() -> TempConversationSnapshot {
        TempConversationSnapshot(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt
        )
    }
}

public extension TempConversationSnapshot {
    func toModel() -> TempConversation {
        TempConversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt
        )
    }
}

public extension TempMessage {
    func toSnapshot() -> TempMessageSnapshot {
        TempMessageSnapshot(
            id: id,
            conversationId: conversationId,
            role: role,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt,
            isAcknowledged: isAcknowledged
        )
    }
}

public extension TempMessageSnapshot {
    func toModel() -> TempMessage {
        TempMessage(
            id: id,
            conversationId: conversationId,
            role: role,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt,
            isAcknowledged: isAcknowledged
        )
    }

    func toMessageSnapshot(
        seq: Int = 0,
        isDeleted: Bool = false
    ) -> MessageSnapshot {
        MessageSnapshot(
            id: id,
            conversationId: conversationId,
            seq: seq,
            isDeleted: isDeleted,
            role: role,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
