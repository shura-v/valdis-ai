//
//  HistoryState.swift
//  Valdis
//
//  Created by ChatGPT on 2025-12-16.
//

import Foundation
import SwiftData

@Model
public final class HistoryState {
    public var conversationId: UUID = IdGenerator.null
    public var lastSyncAt: Date = Date(timeIntervalSince1970: 0)
    public var lastMessageId: UUID? = nil

    public init(
        conversationId: UUID,
        lastSyncAt: Date = Date(timeIntervalSince1970: 0),
        lastMessageId: UUID? = nil
    ) {
        self.conversationId = conversationId
        self.lastSyncAt = lastSyncAt
        self.lastMessageId = lastMessageId
    }
}

public struct HistoryStateSnapshot: Sendable, Equatable {
    public let conversationId: UUID
    public let lastSyncAt: Date
    public let lastMessageId: UUID?

    public init(
        conversationId: UUID,
        lastSyncAt: Date,
        lastMessageId: UUID?
    ) {
        self.conversationId = conversationId
        self.lastSyncAt = lastSyncAt
        self.lastMessageId = lastMessageId
    }
}

public extension HistoryState {
    func toSnapshot() -> HistoryStateSnapshot {
        HistoryStateSnapshot(
            conversationId: conversationId,
            lastSyncAt: lastSyncAt,
            lastMessageId: lastMessageId
        )
    }
}

public extension HistoryStateSnapshot {
    func toModel() -> HistoryState {
        HistoryState(
            conversationId: conversationId,
            lastSyncAt: lastSyncAt,
            lastMessageId: lastMessageId
        )
    }
}
