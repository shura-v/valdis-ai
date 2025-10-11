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
        guard let message = try modelContext.fetch(fetch).first else { return nil }
        if message.seq == 0 {
            let updated = try assignSequences(conversationId: message.conversationId)
            return updated.first(where: { $0.id == id })?.toSnapshot()
        }
        return message.toSnapshot()
    }
    
    func insert(_ value: Message) async throws {
        try assignSequenceIfNeeded(value)
        modelContext.insert(value)
        try modelContext.save()
    }

    func upsert(_ value: Message) async throws {
        let messageId = value.id
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.text = value.text
            existing.role = value.role
            existing.createdAt = value.createdAt
            existing.updatedAt = value.updatedAt
            existing.conversationId = value.conversationId
            if existing.seq == 0 {
                try assignSequenceIfNeeded(existing)
            }
        } else {
            try assignSequenceIfNeeded(value)
            modelContext.insert(value)
        }
        try modelContext.save()
    }

    func orderedMessages(conversationId: UUID) async throws -> [MessageSnapshot] {
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId }
        )
        var records = try modelContext.fetch(fetch)
        if records.contains(where: { $0.seq == 0 }) {
            records = try assignSequences(conversationId: conversationId)
        }
        records.sort(by: Self.compareBySequence)
        return records.map { $0.toSnapshot() }
    }

    func messages(since seq: Int?, conversationId: UUID) async throws -> [MessageSnapshot] {
        let all = try await orderedMessages(conversationId: conversationId)
        guard let seq else { return all }
        return all.filter { $0.seq > seq }
    }

    func latestMessages(conversationId: UUID, limit: Int) async throws -> [MessageSnapshot] {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [
                SortDescriptor(\.seq, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        fetch.fetchLimit = limit
        var records = try modelContext.fetch(fetch)
        if records.contains(where: { $0.seq == 0 }) {
            records = try assignSequences(conversationId: conversationId)
            records.sort(by: Self.compareBySequence)
            return Array(records.suffix(limit)).map { $0.toSnapshot() }
        }
        records.sort(by: Self.compareBySequence)
        return Array(records.suffix(limit)).map { $0.toSnapshot() }
    }

    func latestAssistant(conversationId: UUID) async throws -> MessageSnapshot? {
        let assistantRaw = MessageRole.assistant.rawValue
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.roleRaw == assistantRaw },
            sortBy: [
                SortDescriptor(\.seq, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        var descriptor = fetch
        descriptor.fetchLimit = 1
        if let message = try modelContext.fetch(descriptor).first {
            if message.seq == 0 {
                _ = try assignSequences(conversationId: conversationId)
                return try modelContext.fetch(descriptor).first?.toSnapshot()
            }
            return message.toSnapshot()
        }
        return nil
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

    private func assignSequenceIfNeeded(_ message: Message) throws {
        guard message.seq == 0 else { return }
        message.seq = try nextSequence(for: message.conversationId)
    }

    private func nextSequence(for conversationId: UUID) throws -> Int {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [SortDescriptor(\.seq, order: .reverse)],
        )
        fetch.fetchLimit = 1
        let current = try modelContext.fetch(fetch).first?.seq ?? 0
        return current + 1
    }

    private static func compareBySequence(_ lhs: Message, _ rhs: Message) -> Bool {
        if lhs.seq == rhs.seq {
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return lhs.seq < rhs.seq
    }

    private func assignSequences(conversationId: UUID) throws -> [Message] {
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
        let records = try modelContext.fetch(fetch)
        var nextSeq = 1
        var didUpdate = false
        for index in records.indices {
            if records[index].seq != nextSeq {
                records[index].seq = nextSeq
                didUpdate = true
            }
            nextSeq += 1
        }
        if didUpdate {
            try modelContext.save()
        }
        return records
    }
}
