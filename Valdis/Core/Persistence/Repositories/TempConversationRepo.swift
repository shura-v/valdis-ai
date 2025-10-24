import Foundation
import SwiftData

@ModelActor
actor TempConversationRepo {
    func create(_ snapshot: TempConversationSnapshot) async throws {
        try modelContext.transaction {
            let targetId = snapshot.id
            let fetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == targetId })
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
            let fetch = FetchDescriptor<TempConversation>(predicate: #Predicate { $0.id == targetId })
            if let record = try modelContext.fetch(fetch).first {
                modelContext.delete(record)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }
}
