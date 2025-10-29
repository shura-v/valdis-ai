import Foundation
import SwiftData

@ModelActor
actor TempMessageRepo {
    func create(_ snapshot: TempMessageSnapshot) async throws {
        let targetId = snapshot.id
        try modelContext.transaction {
            let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == targetId })
            if try modelContext.fetch(fetch).isEmpty {
                modelContext.insert(snapshot.toModel())
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    func acknowledge(_ snapshot: TempMessageSnapshot) async throws -> Bool {
        let targetId = snapshot.id
        var didAcknowledge = false

        try modelContext.transaction {
            let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == targetId })
            guard let record = try modelContext.fetch(fetch).first else { return }

            if record.text != snapshot.text {
                record.text = snapshot.text
            }

            if record.role != snapshot.role {
                record.role = snapshot.role
            }

            if record.createdAt != snapshot.createdAt {
                record.createdAt = snapshot.createdAt
            }

            if record.updatedAt != snapshot.updatedAt {
                record.updatedAt = snapshot.updatedAt
            }

            if record.isAcknowledged == false {
                record.isAcknowledged = true
            }

            didAcknowledge = true

            if modelContext.hasChanges {
                try modelContext.save()
            }
        }

        return didAcknowledge
    }

    func delete(_ id: UUID) async throws {
        try modelContext.transaction {
            let targetId = id
            let fetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == targetId })
            if let record = try modelContext.fetch(fetch).first {
                modelContext.delete(record)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }
}
