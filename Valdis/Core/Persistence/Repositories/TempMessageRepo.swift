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

    func hasPendingMessages(conversationId: UUID) async throws -> Bool {
        var fetch = FetchDescriptor<TempMessage>(
            predicate: #Predicate {
                $0.conversationId == conversationId && $0.isAcknowledged == false
            }
        )
        fetch.fetchLimit = 1
        return try modelContext.fetch(fetch).isEmpty == false
    }
}
