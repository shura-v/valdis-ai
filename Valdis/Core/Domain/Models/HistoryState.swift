//
//  HistoryState.swift
//  Valdis
//
//  Created by ChatGPT on 2025-12-16.
//

import Foundation
import SwiftData

@Model
final class HistoryState {
    var conversationId: UUID = IdGenerator.null
    var lastSyncAt: Date = Date(timeIntervalSince1970: 0)
    var lastMessageId: UUID? = nil
    var initialSyncCompleted: Bool = false
    var metadataJSON: Data = Data()

    init(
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

struct HistoryStateSnapshot: Sendable, Equatable {
    let conversationId: UUID
    let lastSyncAt: Date
    let lastMessageId: UUID?
    let initialSyncCompleted: Bool

    init(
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

extension HistoryState {
    func toSnapshot() -> HistoryStateSnapshot {
        HistoryStateSnapshot(
            conversationId: conversationId,
            lastSyncAt: lastSyncAt,
            lastMessageId: lastMessageId,
            initialSyncCompleted: initialSyncCompleted
        )
    }
}

extension HistoryStateSnapshot {
    func toModel() -> HistoryState {
        HistoryState(
            conversationId: conversationId,
            lastSyncAt: lastSyncAt,
            lastMessageId: lastMessageId,
            initialSyncCompleted: initialSyncCompleted
        )
    }
}
