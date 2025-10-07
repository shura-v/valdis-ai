//
//  ConversationRepo.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//


import Foundation
import SwiftData


@ModelActor
actor ConversationRepo {
    public func upsert(_ value: Conversation) async throws {
        let targetId = value.id
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == targetId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.title = value.title
            existing.lastActivityAt = value.lastActivityAt
            existing.createdAt = value.createdAt
            try modelContext.save()
        } else {
            modelContext.insert(value)
            try modelContext.save()
        }
    }

    public func updateLastActivity(conversationId: UUID, timestamp: Date) async throws {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.lastActivityAt = timestamp
            try modelContext.save()
        }
    }
}
