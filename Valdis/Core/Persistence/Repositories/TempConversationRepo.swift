import Foundation
import SwiftData

@ModelActor
actor TempConversationRepo {
    func create(_ snapshot: TempConversationSnapshot) async throws {
        let targetId = snapshot.id
        try modelContext.transaction {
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

    func listOrderedByActivity() async throws -> [TempConversationSnapshot] {
        let fetch = FetchDescriptor<TempConversation>(
            sortBy: [
                SortDescriptor(\TempConversation.lastActivityAt, order: .reverse),
                SortDescriptor(\TempConversation.createdAt, order: .reverse),
                SortDescriptor(\TempConversation.id, order: .forward)
            ]
        )
        return try modelContext.fetch(fetch).map { $0.toSnapshot() }
    }
}
