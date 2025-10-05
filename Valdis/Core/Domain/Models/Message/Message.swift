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
    /// Stable app-level ID (distinct from SwiftData's internal ID)
    public var id: UUID = UUID.null

    /// Foreign key → Conversation.id
    public var conversationId: UUID = UUID.null

    /// "user" | "assistant" | "system"
    public var role: MessageRole = MessageRole.user

    /// Message content (streamed into during generation)
    public var text: String = ""

    /// "streaming" | "complete" | "error" | "cancelled"
    public var state: MessageState = MessageState.complete

    /// Creation timestamp (UTC)
    public var createdAt: Date = Date()

    /// Optional back-reference for retries
    public var retryOfMessageId: UUID = UUID.null

    /// Snapshot of ProviderInstance used when the message started (for reproducible retries)
    public var usedInstanceId: UUID = UUID.null

    /// Snapshot of resource/model identifier used when the message started
    public var usedResourceId: String = ""

    public init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: MessageRole,
        text: String,
        state: MessageState,
        createdAt: Date,
        retryOfMessageId: UUID = UUID.null,
        usedInstanceId: UUID = UUID.null,
        usedResourceId: String = ""
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.text = text
        self.state = state
        self.createdAt = createdAt
        self.retryOfMessageId = retryOfMessageId
        self.usedInstanceId = usedInstanceId
        self.usedResourceId = usedResourceId
    }

    // MARK: - Simple state helpers (optional)

    public func beginStreaming() { self.state = .streaming }
    public func markComplete() { self.state = .complete }
    public func markError() { self.state = .error }
    public func cancel() { self.state = .cancelled }
}

// MARK: - Sendable snapshot for cross-actor use

public struct MessageSnapshot: Sendable {
    public let id: UUID
    public let conversationId: UUID
    public let role: MessageRole
    public let text: String
    public let state: MessageState
    public let createdAt: Date
    public let retryOfMessageId: UUID
    public let usedInstanceId: UUID
    public let usedResourceId: String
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
            retryOfMessageId: self.retryOfMessageId,
            usedInstanceId: self.usedInstanceId,
            usedResourceId: self.usedResourceId
        )
    }
}
