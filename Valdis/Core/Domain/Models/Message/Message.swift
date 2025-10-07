//
//  Message.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData


@Model
public final class Message {
    public var id: UUID = UUID.null
    public var conversationId: UUID = UUID.null
    public var role: MessageRole = .user
    public var text: String = ""
    public var state: MessageState = .complete
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: MessageRole,
        text: String,
        state: MessageState,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.text = text
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct MessageSnapshot: Sendable {
    public let id: UUID
    public let conversationId: UUID
    public let role: MessageRole
    public let text: String
    public let state: MessageState
    public let createdAt: Date
    public let updatedAt: Date
}

public extension Message {
    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: self.id,
            conversationId: self.conversationId,
            role: self.role,
            text: self.text,
            state: self.state,
            createdAt: self.createdAt,
            updatedAt: self.updatedAt
        )
    }
}
