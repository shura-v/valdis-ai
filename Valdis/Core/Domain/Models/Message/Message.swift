//
//  Message.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
@preconcurrency import SwiftData


public struct MessageError: Codable, Equatable, Sendable {
    public let message: String
    public let details: [String: String]

    public init(message: String, details: [String: String] = [:]) {
        self.message = message
        self.details = details
    }
}

@Model
public final class Message {
    /// Stable app-level ID (distinct from SwiftData's internal ID)
    public var id: UUID = UUID.null

    /// Foreign key → Conversation.id
    public var conversationId: UUID = UUID.null

    /// Backing storage for MessageRole
    public var roleRaw: String = MessageRole.user.rawValue
    /// "user" | "assistant" | "system"
    public var role: MessageRole {
        get { MessageRole(rawValue: roleRaw) ?? .user }
        set { roleRaw = newValue.rawValue }
    }

    /// Message content (streamed into during generation)
    public var text: String = ""

    /// Serialized payload for `MessageError`
    public var errorPayload: Data? = nil

    public var error: MessageError? {
        get {
            guard let errorPayload else { return nil }
            return try? JSONDecoder().decode(MessageError.self, from: errorPayload)
        }
        set {
            errorPayload = newValue.flatMap { try? JSONEncoder().encode($0) }
        }
    }

    /// Creation timestamp (UTC)
    public var createdAt: Date = Date()

    /// Last update timestamp (UTC)
    public var updatedAt: Date = Date()

    public init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: MessageRole,
        text: String,
        createdAt: Date,
        updatedAt: Date,
        error: MessageError? = nil
    ) {
        self.id = id
        self.conversationId = conversationId
        self.roleRaw = role.rawValue
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.error = error
    }
}

// MARK: - Sendable snapshot for cross-actor use

public struct MessageSnapshot: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    public let conversationId: UUID
    public let role: MessageRole
    public let text: String
    public let createdAt: Date
    public let updatedAt: Date
    public let error: MessageError?
}

public extension Message {
    func toSnapshot() -> MessageSnapshot {
        MessageSnapshot(
            id: self.id,
            conversationId: self.conversationId,
            role: self.role,
            text: self.text,
            createdAt: self.createdAt,
            updatedAt: self.updatedAt,
            error: self.error
        )
    }
}
