import Foundation
import SwiftData

@ModelActor
actor HistoryStateRepo {
    func load(conversationId: UUID) async throws -> HistoryStateSnapshot? {
        let descriptor = FetchDescriptor<HistoryState>(
            predicate: #Predicate { $0.conversationId == conversationId }
        )
        return try modelContext.fetch(descriptor).first?.toSnapshot()
    }

    func upsert(_ snapshot: HistoryStateSnapshot) async throws {
        let targetId = snapshot.conversationId
        try modelContext.transaction {
            let descriptor = FetchDescriptor<HistoryState>(
                predicate: #Predicate { $0.conversationId == targetId }
            )
            if let existing = try modelContext.fetch(descriptor).first {
                existing.lastSyncAt = snapshot.lastSyncAt
                existing.lastMessageId = snapshot.lastMessageId
                existing.initialSyncCompleted = snapshot.initialSyncCompleted
            } else {
                modelContext.insert(snapshot.toModel())
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    func remove(conversationId: UUID) async throws {
        try modelContext.transaction {
            let descriptor = FetchDescriptor<HistoryState>(
                predicate: #Predicate { $0.conversationId == conversationId }
            )
            if let existing = try modelContext.fetch(descriptor).first {
                modelContext.delete(existing)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }

    func reset() async throws {
        try modelContext.transaction {
            let descriptor = FetchDescriptor<HistoryState>()
            for state in try modelContext.fetch(descriptor) {
                modelContext.delete(state)
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        }
    }
}
