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
        SortDescriptor(\.createdAt, order: .forward),
        SortDescriptor(\.seq, order: .forward),
        SortDescriptor(\.id, order: .forward)
    ]
    
    private static let reverseTimelineSortDescriptors: [SortDescriptor<Message>] = [
        SortDescriptor(\.createdAt, order: .reverse),
        SortDescriptor(\.seq, order: .reverse),
        SortDescriptor(\.id, order: .reverse)
    ]
    
    func importMessage(_ dto: MessageDTO) async throws {
        try modelContext.transaction {
            _ = try Self.apply(dto: dto, in: modelContext)
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }
    
    func importMessages(_ dtos: [MessageDTO]) async throws {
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
    
    func snapshot(_ id: UUID) async throws -> MessageSnapshot? {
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
            existing.kind = value.kind
            existing.origin = value.origin
            existing.attachmentIDs = value.attachmentIDs
            existing.createdAt = value.createdAt
            existing.updatedAt = value.updatedAt
            existing.conversationId = value.conversationId
            existing.isSoftDeleted = value.isDeleted
        } else {
            let model = value.toModel()
            modelContext.insert(model)
        }
        try modelContext.save()
    }
    
    func updateText(
        _ id: UUID,
        text: String,
        attachmentIDs: [UUID]? = nil,
        updatedAt: Date
    ) async throws -> MessageSnapshot? {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        guard let existing = try modelContext.fetch(fetch).first else { return nil }
        existing.text = text
        if let attachmentIDs {
            existing.attachmentIDs = attachmentIDs
        }
        existing.updatedAt = updatedAt
        if modelContext.hasChanges {
            try modelContext.save()
        }
        return existing.toSnapshot()
    }
    
    func markDeletedAfter(
        reference: MessageSnapshot,
        updatedAt: Date
    ) async throws -> [MessageSnapshot] {
        // Cheap existence check: ensure the reference message exists in this conversation.
        let refId = reference.id
        let refConvId = reference.conversationId
        var refFetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.id == refId && $0.conversationId == refConvId }
        )
        refFetch.fetchLimit = 1
        guard (try modelContext.fetch(refFetch).first) != nil else {
            return []
        }
        var updated: [MessageSnapshot] = []
        do {
            try modelContext.transaction {
                let refCreatedAt = reference.createdAt
                let refSeq = reference.seq
                let refId = reference.id

                // Fetch candidate messages after the reference; UUID tie-break is applied in-memory via isAfter().
                let txFetch = FetchDescriptor<Message>(
                    predicate: #Predicate {
                        $0.conversationId == refConvId && (
                            $0.createdAt > refCreatedAt ||
                            ($0.createdAt == refCreatedAt && $0.seq > refSeq) ||
                            ($0.createdAt == refCreatedAt && $0.seq == refSeq && $0.id != refId)
                        )
                    }
                )
                let tail = try modelContext.fetch(txFetch)
                for record in tail {
                    guard Self.isAfter(record, reference: reference) else { continue }
                    record.isSoftDeleted = true
                    record.updatedAt = updatedAt
                    updated.append(record.toSnapshot())
                }

                try modelContext.save()
            }
        } catch {
            throw error
        }
        return updated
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
                existing.kind = durable.kind
                existing.origin = durable.origin
                existing.text = durable.text
                existing.attachmentIDs = durable.attachmentIDs
                existing.isSoftDeleted = durable.isDeleted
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
    
    func orderedMessages(
        conversationId: UUID,
        tailLimit: Int? = nil,
        includeLatestSummary: Bool = false
    ) async throws -> [MessageSnapshot] {
        if let tailLimit, tailLimit > 0 {
            var fetch = FetchDescriptor<Message>(
                predicate: #Predicate { $0.conversationId == conversationId && $0.isSoftDeleted == false },
                sortBy: Self.reverseTimelineSortDescriptors
            )
            fetch.fetchLimit = tailLimit
            let records = try modelContext.fetch(fetch)
            var snapshots = Array(records.reversed().map { $0.toSnapshot() })

            if includeLatestSummary {
                let summaryKindRaw = MessageKind.summaryCheckpoint.rawValue
                var summaryFetch = FetchDescriptor<Message>(
                    predicate: #Predicate {
                        $0.conversationId == conversationId &&
                        $0.isSoftDeleted == false &&
                        $0.kindRaw == summaryKindRaw
                    },
                    sortBy: Self.reverseTimelineSortDescriptors
                )
                summaryFetch.fetchLimit = 1
                if let summary = try modelContext.fetch(summaryFetch).first?.toSnapshot(),
                   snapshots.contains(where: { $0.id == summary.id }) == false {
                    snapshots.append(summary)
                }
            }

            return snapshots.sorted(by: Self.timelineSort)
        }

        let fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isSoftDeleted == false },
            sortBy: Self.timelineSortDescriptors
        )
        return try modelContext.fetch(fetch).map { $0.toSnapshot() }
    }

    private static func timelineSort(_ lhs: MessageSnapshot, _ rhs: MessageSnapshot) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }
        if lhs.seq != rhs.seq {
            return lhs.seq < rhs.seq
        }
        return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
    }
    
    func latestMessages(conversationId: UUID, limit: Int) async throws -> [MessageSnapshot] {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isSoftDeleted == false },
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
                $0.isSoftDeleted == false
            },
            sortBy: Self.reverseTimelineSortDescriptors
        )
        fetch.fetchLimit = 1
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }
    
    func deleteConversation(_ id: UUID) async throws {
        var attachmentSnapshots: [AttachmentSnapshot] = []
        try modelContext.transaction {
            let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.conversationId == id })
            let messages = try modelContext.fetch(fetch)
            guard messages.isEmpty == false else { return }

            for message in messages {
                if message.attachmentIDs.isEmpty == false {
                    for attachmentID in message.attachmentIDs {
                        let attachmentFetch = FetchDescriptor<Attachment>(
                            predicate: #Predicate { $0.id == attachmentID }
                        )
                        if let attachment = try modelContext.fetch(attachmentFetch).first {
                            attachmentSnapshots.append(attachment.toSnapshot())
                            modelContext.delete(attachment)
                        }
                    }
                }
            }

            for message in messages {
                modelContext.delete(message)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }

        AttachmentFileCleanup.removeFiles(for: attachmentSnapshots)
    }
    
    func delete(_ id: UUID) async throws {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        guard let message = try modelContext.fetch(fetch).first else { return }
        modelContext.delete(message)
        try modelContext.save()
    }

    func softDelete(_ id: UUID, updatedAt: Date) async throws {
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        guard let message = try modelContext.fetch(fetch).first else { return }
        if message.isSoftDeleted == false {
            message.isSoftDeleted = true
        }
        message.updatedAt = updatedAt
        if modelContext.hasChanges {
            try modelContext.save()
        }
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
            isSoftDeleted: dto.is_deleted,
            role: dto.role,
            kind: dto.kind,
            origin: .text,
            text: dto.text,
            createdAt: dto.created_at,
            updatedAt: dto.updated_at,
            attachmentIDs: dto.attachment_ids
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
        if message.kind != dto.kind {
            message.kind = dto.kind
        }
        if message.text != dto.text {
            message.text = dto.text
        }
        if message.attachmentIDs != dto.attachment_ids {
            message.attachmentIDs = dto.attachment_ids
        }
        if message.createdAt != dto.created_at {
            message.createdAt = dto.created_at
        }
        if message.updatedAt != dto.updated_at {
            message.updatedAt = dto.updated_at
        }
        if message.isSoftDeleted != dto.is_deleted {
            message.isSoftDeleted = dto.is_deleted
        }
    }

    private static func isAfter(_ message: Message, reference: MessageSnapshot) -> Bool {
        if message.createdAt != reference.createdAt {
            return message.createdAt > reference.createdAt
        }
        if message.seq != reference.seq {
            return message.seq > reference.seq
        }
        return message.id.uuidString.lowercased() > reference.id.uuidString.lowercased()
    }

}
