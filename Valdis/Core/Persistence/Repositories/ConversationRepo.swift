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
            existing.state = value.state
            try modelContext.save()
        } else {
            modelContext.insert(value)
            try modelContext.save()
        }
    }

    public func create(
        title: String? = nil,
        createdAt: Date = Date(),
        state: ConversationState = .idle
    ) async throws -> UUID {
        let conversation = Conversation(
            id: UUID(),
            title: title,
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: state
        )
        modelContext.insert(conversation)
        try modelContext.save()
        return conversation.id
    }

    public func create(
        id: UUID,
        title: String? = nil,
        createdAt: Date = Date(),
        state: ConversationState = .idle
    ) async throws {
        if try await find(id) != nil {
            return
        }

        let conversation = Conversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: createdAt,
            state: state
        )
        modelContext.insert(conversation)
        try modelContext.save()
    }

    @discardableResult
    public func rename(_ id: UUID, title: String?) async throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        guard let conversation = try modelContext.fetch(fetch).first else {
            return nil
        }

        conversation.title = title
        try modelContext.save()

        return conversation.toSnapshot()
    }

    @discardableResult
    public func delete(_ id: UUID) async throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        guard let conversation = try modelContext.fetch(fetch).first else {
            return nil
        }

        let snapshot = conversation.toSnapshot()
        modelContext.delete(conversation)
        try modelContext.save()
        return snapshot
    }

    public func find(_ id: UUID) async throws -> Conversation? {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first
    }

    public func snapshot(_ id: UUID) async throws -> ConversationSnapshot? {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    public func listOrderedByActivity() async throws -> [ConversationSnapshot] {
        let fetch = FetchDescriptor<Conversation>(
            sortBy: [
                SortDescriptor(\Conversation.lastActivityAt, order: .reverse),
                SortDescriptor(\Conversation.createdAt, order: .reverse)
            ]
        )
        return try modelContext.fetch(fetch).map { $0.toSnapshot() }
    }

    public func markActivity(conversationId: UUID, at date: Date) async throws {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.lastActivityAt = date
            try modelContext.save()
        }
    }

    public func updateState(conversationId: UUID, state: ConversationState) async throws {
        let fetch = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == conversationId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.state = state
            try modelContext.save()
        }
    }

    public func resetStreamingStates() async throws {
        let streamingStateRaw = ConversationStateCase.streaming.rawValue
        let fetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.stateRaw == streamingStateRaw }
        )
        let conversations = try modelContext.fetch(fetch)
        guard conversations.isEmpty == false else { return }
        for conversation in conversations {
            conversation.state = .idle
        }
        try modelContext.save()
    }
}
