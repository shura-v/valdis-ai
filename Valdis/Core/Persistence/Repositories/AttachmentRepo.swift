import Foundation
import SwiftData

@ModelActor
actor AttachmentRepo {
    func snapshot(_ id: UUID) async throws -> AttachmentSnapshot? {
        let fetch = FetchDescriptor<Attachment>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    func snapshots(ids: [UUID]) async throws -> [AttachmentSnapshot] {
        guard ids.isEmpty == false else { return [] }
        var results: [AttachmentSnapshot] = []
        results.reserveCapacity(ids.count)
        for id in ids {
            let fetch = FetchDescriptor<Attachment>(predicate: #Predicate { $0.id == id })
            if let record = try modelContext.fetch(fetch).first {
                results.append(record.toSnapshot())
            }
        }
        return results
    }

    func upsert(_ value: AttachmentSnapshot) async throws {
        let targetID = value.id
        let fetch = FetchDescriptor<Attachment>(predicate: #Predicate { $0.id == targetID })
        if let existing = try modelContext.fetch(fetch).first {
            existing.conversationId = value.conversationId
            existing.kind = value.kind
            existing.mimeType = value.mimeType
            existing.width = value.width
            existing.height = value.height
            existing.byteSize = value.byteSize
            existing.sha256 = value.sha256
            existing.originalRelativePath = value.originalRelativePath
            existing.previewRelativePath = value.previewRelativePath
            existing.createdAt = value.createdAt
            existing.caption = value.caption
        } else {
            modelContext.insert(value.toModel())
        }

        if modelContext.hasChanges {
            try modelContext.save()
        }
    }

    func delete(_ id: UUID) async throws {
        let fetch = FetchDescriptor<Attachment>(predicate: #Predicate { $0.id == id })
        guard let record = try modelContext.fetch(fetch).first else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    func delete(ids: [UUID]) async throws {
        guard ids.isEmpty == false else { return }
        var records: [Attachment] = []
        records.reserveCapacity(ids.count)
        for id in ids {
            let fetch = FetchDescriptor<Attachment>(predicate: #Predicate { $0.id == id })
            if let record = try modelContext.fetch(fetch).first {
                records.append(record)
            }
        }
        guard records.isEmpty == false else { return }
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
    }

    func assignConversation(ids: [UUID], conversationId: UUID) async throws {
        guard ids.isEmpty == false else { return }
        var didChange = false
        for id in ids {
            let fetch = FetchDescriptor<Attachment>(predicate: #Predicate { $0.id == id })
            guard let record = try modelContext.fetch(fetch).first else { continue }
            if record.conversationId != conversationId {
                record.conversationId = conversationId
                didChange = true
            }
        }
        if didChange, modelContext.hasChanges {
            try modelContext.save()
        }
    }
}
