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
    private static let timelineSortDescriptors: [SortDescriptor<Message>] = [
        SortDescriptor(\.updatedAt, order: .forward),
        SortDescriptor(\.createdAt, order: .forward),
        SortDescriptor(\.seq, order: .forward),
        SortDescriptor(\.id, order: .forward)
    ]

    private static let reverseTimelineSortDescriptors: [SortDescriptor<Message>] = [
        SortDescriptor(\.updatedAt, order: .reverse),
        SortDescriptor(\.createdAt, order: .reverse),
        SortDescriptor(\.seq, order: .reverse),
        SortDescriptor(\.id, order: .reverse)
    ]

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
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }
    
    func insert(_ value: MessageSnapshot) async throws {
        let model = value.toModel()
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
        } else {
            let model = value.toModel()
            modelContext.insert(model)
        }
        try modelContext.save()
    }

    func promote(temp: TempMessageSnapshot, durable: MessageSnapshot) async throws {
        guard temp.id == durable.id else {
            throw TempPromotionError.identifierMismatch(expected: temp.id, actual: durable.id)
        }

        try modelContext.transaction {
            let durableFetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == durable.id })
            if let existing = try modelContext.fetch(durableFetch).first {
                existing.conversationId = durable.conversationId
                existing.role = durable.role
                existing.text = durable.text
                existing.isDeleted = durable.isDeleted
                existing.seq = durable.seq
                existing.createdAt = durable.createdAt
                existing.updatedAt = durable.updatedAt
            } else {
                let model = durable.toModel()
                modelContext.insert(model)
            }

            let tempId = temp.id
            let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == tempId })
            if let record = try modelContext.fetch(tempFetch).first {
                modelContext.delete(record)
            }

            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    func orderedMessages(conversationId: UUID) async throws -> [MessageSnapshot] {
        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false },
            sortBy: Self.timelineSortDescriptors
        )
        return try modelContext.fetch(fetch).map { $0.toSnapshot() }
    }

    func latestMessages(conversationId: UUID, limit: Int) async throws -> [MessageSnapshot] {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false },
            sortBy: Self.reverseTimelineSortDescriptors
        )
        fetch.fetchLimit = limit
        let records = try modelContext.fetch(fetch)
        return records.reversed().map { $0.toSnapshot() }
    }

    func latestAssistant(conversationId: UUID) async throws -> MessageSnapshot? {
        let assistantRaw = MessageRole.assistant.rawValue
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate {
                $0.conversationId == conversationId &&
                    $0.roleRaw == assistantRaw &&
                    $0.isDeleted == false
            },
            sortBy: Self.reverseTimelineSortDescriptors
        )
        fetch.fetchLimit = 1
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    func highestAcknowledgedSequence(
        conversationId: UUID,
        excluding pendingMessageIds: Set<UUID>
    ) async throws -> Int? {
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

    func historySnapshots(conversationId: UUID) async throws -> [MessageSnapshot] {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.conversationId == conversationId })
        let records = try modelContext.fetch(fetch)
        let ordered = records.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt < rhs.updatedAt
            }
            return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
        }
        return ordered.map { $0.toSnapshot() }
    }

    private static func apply(dto: MessageDTO, in context: ModelContext) throws -> Message {
        if let byId = try context.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == dto.id })).first {
            try update(byId, with: dto, in: context)
            return byId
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

    private static func update(
        _ message: Message,
        with dto: MessageDTO,
        in context: ModelContext
    ) throws {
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
