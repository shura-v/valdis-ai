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
    public var initialSyncCompleted: Bool = false
    public var metadataJSON: Data = Data()

    public init(
        conversationId: UUID,
        lastSyncAt: Date = Date(timeIntervalSince1970: 0),
        lastMessageId: UUID? = nil,
        initialSyncCompleted: Bool = false
    ) {
        self.conversationId = conversationId
        self.lastSyncAt = lastSyncAt
        self.lastMessageId = lastMessageId
        self.initialSyncCompleted = initialSyncCompleted
    }
}

public struct HistoryStateSnapshot: Sendable, Equatable {
    public let conversationId: UUID
    public let lastSyncAt: Date
    public let lastMessageId: UUID?
    public let initialSyncCompleted: Bool

    public init(
        conversationId: UUID,
        lastSyncAt: Date,
        lastMessageId: UUID?,
        initialSyncCompleted: Bool
    ) {
        self.conversationId = conversationId
        self.lastSyncAt = lastSyncAt
        self.lastMessageId = lastMessageId
        self.initialSyncCompleted = initialSyncCompleted
    }
}

public extension HistoryState {
    func toSnapshot() -> HistoryStateSnapshot {
        HistoryStateSnapshot(
            conversationId: conversationId,
            lastSyncAt: lastSyncAt,
            lastMessageId: lastMessageId,
            initialSyncCompleted: initialSyncCompleted
        )
    }
}

public extension HistoryStateSnapshot {
    func toModel() -> HistoryState {
        HistoryState(
            conversationId: conversationId,
            lastSyncAt: lastSyncAt,
            lastMessageId: lastMessageId,
            initialSyncCompleted: initialSyncCompleted
        )
    }
}
