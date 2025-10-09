//
//  MessageRepo.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//

import Foundation
import SwiftData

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

    func upsert(_ value: Message) async throws {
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

    func orderedMessages(conversationId: UUID) async throws -> [MessageSnapshot] {
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
        return try modelContext.fetch(fetch).map { $0.toSnapshot() }
    }

    func messages(after messageId: UUID?, conversationId: UUID) async throws -> [MessageSnapshot] {
        let all = try await orderedMessages(conversationId: conversationId)
        guard let messageId else { return all }
        guard let index = all.firstIndex(where: { $0.id == messageId }) else { return all }
        let nextIndex = all.index(after: index)
        guard nextIndex < all.endIndex else { return [] }
        return Array(all[nextIndex...])
    }

    func latestAssistant(conversationId: UUID) async throws -> MessageSnapshot? {
        let assistantRaw = MessageRole.assistant.rawValue
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.roleRaw == assistantRaw },
            sortBy: [
                SortDescriptor(\.createdAt, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        var descriptor = fetch
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.toSnapshot()
    }

    func markStreamingAsCancelled() async throws {
        let streamingState = MessageState.streaming.rawValue
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.stateRaw == streamingState })
        let streaming = try modelContext.fetch(fetch)
        guard streaming.isEmpty == false else { return }
        let now = Date()
        for message in streaming {
            message.state = .cancelled
            message.updatedAt = now
        }
        try modelContext.save()
    }

    func deleteConversation(_ id: UUID) async throws {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.conversationId == id })
        let messages = try modelContext.fetch(fetch)
        guard messages.isEmpty == false else { return }
        for message in messages {
            modelContext.delete(message)
        }
        try modelContext.save()
    }
}
