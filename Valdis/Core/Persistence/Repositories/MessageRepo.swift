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
    public func importMessage(_ dto: MessageDTO) async throws {
        try modelContext.transaction {
            _ = try Self.apply(dto: dto, in: modelContext)
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    public func importMessages(_ dtos: [MessageDTO]) async throws {
        guard dtos.isEmpty == false else { return }
        try modelContext.transaction {
            for dto in dtos {
                _ = try Self.apply(dto: dto, in: modelContext)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    func getSnapshot(_ id: UUID) throws -> MessageSnapshot? {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        guard let message = try modelContext.fetch(fetch).first else { return nil }
        if message.seq == 0 {
            let updated = try assignSequences(conversationId: message.conversationId)
            return updated.first(where: { $0.id == id })?.toSnapshot()
        }
        return message.toSnapshot()
    }
    
    func insert(_ value: MessageSnapshot) async throws {
        let model = value.toModel()
        try assignSequenceIfNeeded(model)
        modelContext.insert(model)
        try modelContext.save()
    }

    func upsert(_ value: MessageSnapshot) async throws {
        let messageId = value.id
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageId })
        if let existing = try modelContext.fetch(fetch).first {
            existing.text = value.text
            existing.role = value.role
            existing.createdAt = value.createdAt
            existing.updatedAt = value.updatedAt
            existing.conversationId = value.conversationId
            existing.isDeleted = value.isDeleted
            if existing.seq == 0 {
                try assignSequenceIfNeeded(existing)
            }
        } else {
            let model = value.toModel()
            try assignSequenceIfNeeded(model)
            modelContext.insert(model)
        }
        try modelContext.save()
    }

    func promote(temp: TempMessageSnapshot, durable: MessageSnapshot) async throws {
        guard temp.id == durable.id else {
            assertionFailure("Temp message id \(temp.id) must match durable id \(durable.id)")
            throw TempPromotionError.identifierMismatch(expected: temp.id, actual: durable.id)
        }

        try modelContext.transaction {
            let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == temp.id })
            if let record = try modelContext.fetch(tempFetch).first {
                modelContext.delete(record)
            }

            let durableFetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == durable.id })
            if let existing = try modelContext.fetch(durableFetch).first {
                existing.conversationId = durable.conversationId
                existing.role = durable.role
                existing.text = durable.text
                existing.isDeleted = durable.isDeleted
                existing.seq = durable.seq
                existing.createdAt = durable.createdAt
                existing.updatedAt = durable.updatedAt
                if existing.seq == 0 {
                    try assignSequenceIfNeeded(existing)
                }
            } else {
                let model = durable.toModel()
                try assignSequenceIfNeeded(model)
                modelContext.insert(model)
            }

            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    func orderedMessages(conversationId: UUID) async throws -> [MessageSnapshot] {
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false }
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
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false },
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
            predicate: #Predicate {
                $0.conversationId == conversationId &&
                    $0.roleRaw == assistantRaw &&
                    $0.isDeleted == false
            },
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

    func highestAcknowledgedSequence(
        conversationId: UUID,
        excluding pendingMessageIds: Set<UUID>
    ) async throws -> Int? {
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false },
            sortBy: [
                SortDescriptor(\.seq, order: .reverse),
                SortDescriptor(\.createdAt, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        var records = try modelContext.fetch(fetch)
        if records.contains(where: { $0.seq == 0 }) {
            records = try assignSequences(conversationId: conversationId)
        }
        records.sort(by: Self.compareBySequence)
        for message in records.reversed() {
            if pendingMessageIds.contains(message.id) == false {
                return message.seq
            }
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

    func delete(_ id: UUID) async throws {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        guard let message = try modelContext.fetch(fetch).first else { return }
        modelContext.delete(message)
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
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false },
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

    private static func apply(dto: MessageDTO, in context: ModelContext) throws -> Message {
        if let byId = try context.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == dto.id })).first {
            update(byId, with: dto)
            return byId
        }

        if let bySeq = try context.fetch(
            FetchDescriptor<Message>(
                predicate: #Predicate { $0.conversationId == dto.conversation_id && $0.seq == dto.seq }
            )
        ).first {
            if bySeq.id != dto.id {
                bySeq.id = dto.id
            }
            update(bySeq, with: dto)
            return bySeq
        }

        let message = Message(
            id: dto.id,
            conversationId: dto.conversation_id,
            seq: dto.seq,
            isDeleted: dto.is_deleted,
            role: dto.role,
            text: dto.text,
            createdAt: dto.created_at,
            updatedAt: dto.updated_at
        )
        context.insert(message)
        return message
    }

    private static func update(_ message: Message, with dto: MessageDTO) {
        if message.conversationId != dto.conversation_id {
            message.conversationId = dto.conversation_id
        }
        if message.seq != dto.seq {
            message.seq = dto.seq
        }
        if message.role != dto.role {
            message.role = dto.role
        }
        if message.text != dto.text {
            message.text = dto.text
        }
        if message.createdAt != dto.created_at {
            message.createdAt = dto.created_at
        }
        if message.updatedAt != dto.updated_at {
            message.updatedAt = dto.updated_at
        }
        if message.isDeleted != dto.is_deleted {
            message.isDeleted = dto.is_deleted
        }
    }
}
