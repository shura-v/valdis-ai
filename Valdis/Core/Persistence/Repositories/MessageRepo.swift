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
    func getSnapshot(_ id: UUID) throws -> MessageSnapshot? {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }
    
    func insert(_ value: Message) async throws {
        modelContext.insert(value)
        try modelContext.save()
    }
    
    func update(_ value: Message) async throws {
        // Update managed if exists, else insert
        let messageId = value.id
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.text = value.text
            existing.state = value.state
            existing.role = value.role
            existing.createdAt = value.createdAt
            existing.retryOfMessageId = value.retryOfMessageId
            existing.usedInstanceId = value.usedInstanceId
            existing.usedResourceId = value.usedResourceId
            existing.conversationId = value.conversationId
        } else {
            modelContext.insert(value)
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
