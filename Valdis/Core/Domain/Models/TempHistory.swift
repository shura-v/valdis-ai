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
    public var stateRaw: String = ConversationStateCase.idle.rawValue
    public var stateErrorMessage: String? = nil

    public var state: ConversationState {
        get {
            guard let stored = ConversationStateCase(rawValue: stateRaw) else { return .idle }
            switch stored {
            case .idle:
                return .idle
            case .streaming:
                return .streaming
            case .error:
                return .error(stateErrorMessage ?? "Unknown error")
            case .legacySending:
                return .idle
            }
        }
        set {
            switch newValue {
            case .idle:
                stateRaw = ConversationStateCase.idle.rawValue
                stateErrorMessage = nil
            case .streaming:
                stateRaw = ConversationStateCase.streaming.rawValue
                stateErrorMessage = nil
            case .error(let message):
                stateRaw = ConversationStateCase.error.rawValue
                stateErrorMessage = message
            }
        }
    }

    public init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date(),
        state: ConversationState = .idle
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
    }
}

@Model
public final class TempMessage {
    public var id: UUID = IdGenerator.null
    public var conversationId: UUID = IdGenerator.null
    public var roleRaw: String = MessageRole.user.rawValue
    public var originRaw: String = MessageOrigin.text.rawValue
    public var text: String = ""
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var isAcknowledged: Bool = false

    public var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    public var origin: MessageOrigin {
        get { MessageOrigin(rawValue: originRaw) ?? .text }
        set { originRaw = newValue.rawValue }
    }

    public init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: MessageRole,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isAcknowledged: Bool = false
    ) {
        self.id = id
        self.conversationId = conversationId
        self.roleRaw = role.rawValue
        self.originRaw = origin.rawValue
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
    public let state: ConversationState

    public init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date,
        state: ConversationState
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
    }
}

public struct TempMessageSnapshot: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let conversationId: UUID
    public let role: MessageRole
    public let origin: MessageOrigin
    public let text: String
    public let createdAt: Date
    public let updatedAt: Date
    public let isAcknowledged: Bool

    public init(
        id: UUID,
        conversationId: UUID,
        role: MessageRole,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isAcknowledged: Bool = false
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.origin = origin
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
            lastActivityAt: lastActivityAt,
            state: state
        )
    }
}

public extension TempConversationSnapshot {
    func toModel() -> TempConversation {
        TempConversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            state: state
        )
    }

    func toConversationSnapshot(isDeleted: Bool = false) -> ConversationSnapshot {
        ConversationSnapshot(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            state: state,
            isDeleted: isDeleted
        )
    }
}

public extension TempMessage {
    func toSnapshot() -> TempMessageSnapshot {
        TempMessageSnapshot(
            id: id,
            conversationId: conversationId,
            role: role,
            origin: origin,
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
            origin: origin,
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
            origin: origin,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
