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
final class TempConversation {
    var id: UUID = IdGenerator.null
    var title: String? = nil
    var createdAt: Date = Date()
    var lastActivityAt: Date = Date()
    var stateRaw: String = ConversationStateCase.idle.rawValue
    var stateErrorTypeRaw: String = ""
    var metadataJSON: Data = Data()

    var state: ConversationState {
        get {
            switch ConversationStateCase(rawValue: stateRaw) {
            case .idle:
                return .idle
            case .streaming:
                return .streaming
            case .error:
                let type = ConversationErrorType(rawValue: stateErrorTypeRaw) ?? .failed
                return .error(type)
            case nil:
                if stateRaw == "sending" { return .idle }
                return .idle
            }
        }
        set {
            switch newValue {
            case .idle:
                stateRaw = ConversationStateCase.idle.rawValue
                stateErrorTypeRaw = ""
            case .streaming:
                stateRaw = ConversationStateCase.streaming.rawValue
                stateErrorTypeRaw = ""
            case .error(let error):
                stateRaw = ConversationStateCase.error.rawValue
                stateErrorTypeRaw = error.rawValue
            }
        }
    }

    init(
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
final class TempMessage {
    var id: UUID = IdGenerator.null
    var conversationId: UUID = IdGenerator.null
    var roleRaw: String = MessageRole.user.rawValue
    var originRaw: String = MessageOrigin.text.rawValue
    var text: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var isAcknowledged: Bool = false
    var metadataJSON: Data = Data()

    var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    var origin: MessageOrigin {
        get { MessageOrigin(rawValue: originRaw) ?? .text }
        set { originRaw = newValue.rawValue }
    }

    init(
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

struct TempConversationSnapshot: Sendable, Identifiable, Equatable {
    let id: UUID
    let title: String?
    let createdAt: Date
    let lastActivityAt: Date
    let state: ConversationState

    init(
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

struct TempMessageSnapshot: Sendable, Identifiable, Equatable {
    let id: UUID
    let conversationId: UUID
    let role: MessageRole
    let origin: MessageOrigin
    let text: String
    let createdAt: Date
    let updatedAt: Date
    let isAcknowledged: Bool

    init(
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

extension TempConversation {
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

extension TempConversationSnapshot {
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

extension TempMessage {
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

extension TempMessageSnapshot {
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
            kind: .chat,
            origin: origin,
            text: text,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
