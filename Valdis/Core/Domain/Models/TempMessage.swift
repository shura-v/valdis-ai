//
//  TempMessage.swift
//  Valdis
//
//  Created by Alexander Vlasov on 7. 1. 2026..
//
import Foundation
import SwiftData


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
    var attachmentIDsJSON: Data = Data()
    var metadataJSON: Data = Data()

    var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    var origin: MessageOrigin {
        get { MessageOrigin(rawValue: originRaw) ?? .text }
        set { originRaw = newValue.rawValue }
    }

    var attachmentIDs: [UUID] {
        get {
            guard attachmentIDsJSON.isEmpty == false else { return [] }
            return (try? JSONDecoder().decode([UUID].self, from: attachmentIDsJSON)) ?? []
        }
        set {
            attachmentIDsJSON = (try? JSONEncoder().encode(newValue)) ?? Data()
        }
    }

    init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: MessageRole,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isAcknowledged: Bool = false,
        attachmentIDs: [UUID] = []
    ) {
        self.id = id
        self.conversationId = conversationId
        self.roleRaw = role.rawValue
        self.originRaw = origin.rawValue
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isAcknowledged = isAcknowledged
        self.attachmentIDs = attachmentIDs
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
            isAcknowledged: isAcknowledged,
            attachmentIDs: attachmentIDs
        )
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
    let attachmentIDs: [UUID]

    init(
        id: UUID,
        conversationId: UUID,
        role: MessageRole,
        origin: MessageOrigin = .text,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        isAcknowledged: Bool = false,
        attachmentIDs: [UUID] = []
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.origin = origin
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isAcknowledged = isAcknowledged
        self.attachmentIDs = attachmentIDs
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
            isAcknowledged: isAcknowledged,
            attachmentIDs: attachmentIDs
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
            updatedAt: updatedAt,
            attachmentIDs: attachmentIDs
        )
    }
}
