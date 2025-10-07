//
//  MessageRepo.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//

import Foundation
import SwiftData

public struct MessagePage {
    public let items: [Message]
    public let hasMore: Bool
}

@ModelActor
actor MessageRepo {
    func getSnapshot(_ id: UUID) async throws -> MessageSnapshot? {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    func insert(_ value: Message) async throws {
        modelContext.insert(value)
        try modelContext.save()
    }

    func update(_ value: Message) async throws {
        let messageId = value.id
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.text = value.text
            existing.state = value.state
            existing.role = value.role
            existing.createdAt = value.createdAt
            existing.updatedAt = value.updatedAt
            existing.conversationId = value.conversationId
        } else {
            modelContext.insert(value)
        }
        try modelContext.save()
    }

    func history(conversationId: UUID) async throws -> [MessageSnapshot] {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
        let result = try modelContext.fetch(fetch)
        return result.map { $0.toSnapshot() }
    }

    func messages(after messageId: UUID, conversationId: UUID) async throws -> [MessageSnapshot] {
        guard let anchor = try await getSnapshot(messageId) else { return [] }
        let anchorDate = anchor.createdAt
        let anchorId = anchor.id

        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate {
                $0.conversationId == conversationId && (
                    $0.createdAt > anchorDate ||
                    ($0.createdAt == anchorDate && $0.id != anchorId)
                )
            },
            sortBy: [
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )

        let result = try modelContext.fetch(fetch)
        return result.map { $0.toSnapshot() }
    }

    func lastMessage(in conversationId: UUID) async throws -> MessageSnapshot? {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [
                SortDescriptor(\.createdAt, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        fetch.fetchLimit = 1
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    func cancelStreamingMessages(now: Date = Date()) async throws {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.state == .streaming })
        let stale = try modelContext.fetch(fetch)
        guard stale.isEmpty == false else { return }
        for message in stale {
            message.state = .cancelled
            message.updatedAt = now
        }
        try modelContext.save()
    }

    func page(conversationId: UUID, limit: Int, before cursorMessageId: UUID?) async throws -> MessagePage {
        var predicate: Predicate<Message>
        if let cursorId = cursorMessageId,
           let cursor = try modelContext.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == cursorId })).first {
            let cursorDate = cursor.createdAt
            let cursorUUID = cursor.id
            predicate = #Predicate {
                $0.conversationId == conversationId && (
                    $0.createdAt < cursorDate ||
                    ($0.createdAt == cursorDate && $0.id != cursorUUID)
                )
            }
        } else {
            predicate = #Predicate { $0.conversationId == conversationId }
        }

        // Newest first; fetch limit+1 to compute hasMore
        var fetch = FetchDescriptor<Message>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.createdAt, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ],
        )
        fetch.fetchLimit = max(limit + 1, 1)


        let results = try modelContext.fetch(fetch)
        let hasMore = results.count > limit
        let slice = Array(results.prefix(limit))
        return MessagePage(items: slice, hasMore: hasMore)
    }
}
