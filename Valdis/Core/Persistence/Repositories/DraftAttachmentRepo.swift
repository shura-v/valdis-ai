import Foundation
import SwiftData

@ModelActor
actor DraftAttachmentRepo {
    func snapshot(_ id: UUID) async throws -> DraftAttachmentSnapshot? {
        let fetch = FetchDescriptor<DraftAttachment>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(fetch).first?.toSnapshot()
    }

    func snapshots(ids: [UUID]) async throws -> [DraftAttachmentSnapshot] {
        guard ids.isEmpty == false else { return [] }
        var results: [DraftAttachmentSnapshot] = []
        results.reserveCapacity(ids.count)
        for id in ids {
            let fetch = FetchDescriptor<DraftAttachment>(predicate: #Predicate { $0.id == id })
            if let record = try modelContext.fetch(fetch).first {
                results.append(record.toSnapshot())
            }
        }
        return results
    }

    func upsert(_ value: DraftAttachmentSnapshot) async throws {
        let targetID = value.id
        let fetch = FetchDescriptor<DraftAttachment>(predicate: #Predicate { $0.id == targetID })
        if let existing = try modelContext.fetch(fetch).first {
            existing.kind = value.kind
            existing.mimeType = value.mimeType
            existing.width = value.width
            existing.height = value.height
            existing.byteSize = value.byteSize
            existing.sha256 = value.sha256
            existing.originalRelativePath = value.originalRelativePath
            existing.previewRelativePath = value.previewRelativePath
            existing.createdAt = value.createdAt
            existing.orderIndex = value.orderIndex
            existing.caption = value.caption
        } else {
            modelContext.insert(value.toModel())
        }

        if modelContext.hasChanges {
            try modelContext.save()
        }
    }

    func delete(_ id: UUID) async throws {
        let fetch = FetchDescriptor<DraftAttachment>(predicate: #Predicate { $0.id == id })
        guard let record = try modelContext.fetch(fetch).first else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    func delete(ids: [UUID]) async throws {
        guard ids.isEmpty == false else { return }
        var records: [DraftAttachment] = []
        records.reserveCapacity(ids.count)
        for id in ids {
            let fetch = FetchDescriptor<DraftAttachment>(predicate: #Predicate { $0.id == id })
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
}
