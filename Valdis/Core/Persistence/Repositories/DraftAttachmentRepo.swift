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
        let records = try modelContext.fetch(FetchDescriptor<DraftAttachment>())
            .filter { ids.contains($0.id) }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.toSnapshot()) })
        return ids.compactMap { byID[$0] }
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
        let records = try modelContext.fetch(FetchDescriptor<DraftAttachment>())
            .filter { ids.contains($0.id) }
        guard records.isEmpty == false else { return }
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
    }
}
