import Foundation
import SwiftData

@ModelActor
actor MessageStore {
    func promote(
        temp: TempMessageSnapshot,
        durable: MessageSnapshot
    ) async throws -> MessagePromotionResult {
        guard temp.id == durable.id else {
            throw TempPromotionError.identifierMismatch(expected: temp.id, actual: durable.id)
        }

        var transaction = TransactionResult.empty

        try modelContext.transaction {
            let previousCursor = try Self.currentCursor(
                conversationId: durable.conversationId,
                in: modelContext
            )

            let promotion = try Self.applyPromotion(
                temp: temp,
                durable: durable,
                in: modelContext
            )

            let candidateCursor = try Self.currentCursor(
                conversationId: durable.conversationId,
                in: modelContext
            )

            let finalCursor: MessagePromotionCursor
            if candidateCursor.isLexicographicallyBefore(previousCursor) {
                finalCursor = previousCursor
            } else {
                finalCursor = candidateCursor
            }

            transaction = TransactionResult(
                promotedIDs: promotion.promotedIDs,
                cursor: finalCursor,
                advanced: previousCursor.isLexicographicallyBefore(finalCursor)
            )

            if modelContext.hasChanges {
                try modelContext.save()
            }
        }

        return MessagePromotionResult(
            promotedMessageIDs: transaction.promotedIDs,
            cursor: transaction.cursor,
            didAdvanceCursor: transaction.advanced
        )
    }
}

struct MessagePromotionResult: Equatable, Sendable {
    var promotedMessageIDs: [UUID]
    var cursor: MessagePromotionCursor
    var didAdvanceCursor: Bool
}

struct MessagePromotionCursor: Equatable, Sendable {
    var lastSyncTimestamp: Date
    var lastMessageID: UUID?

    init(lastSyncTimestamp: Date = Date(timeIntervalSince1970: 0), lastMessageID: UUID? = nil) {
        self.lastSyncTimestamp = lastSyncTimestamp
        self.lastMessageID = lastMessageID
    }

    func isLexicographicallyBefore(_ other: MessagePromotionCursor) -> Bool {
        if lastSyncTimestamp != other.lastSyncTimestamp {
            return lastSyncTimestamp < other.lastSyncTimestamp
        }
        let lhsIdentifier = lastMessageID?.uuidString.lowercased() ?? ""
        let rhsIdentifier = other.lastMessageID?.uuidString.lowercased() ?? ""
        return lhsIdentifier < rhsIdentifier
    }
}

private extension MessagePromotionCursor {
    func isLexicographicallyAfter(_ other: MessagePromotionCursor) -> Bool {
        other.isLexicographicallyBefore(self)
    }
}

private extension MessageStore {
    struct TransactionResult {
        var promotedIDs: [UUID]
        var cursor: MessagePromotionCursor
        var advanced: Bool

        static let empty = TransactionResult(
            promotedIDs: [],
            cursor: MessagePromotionCursor(),
            advanced: false
        )
    }

    struct PromotionOutcome {
        var promotedIDs: [UUID]
    }

    static func currentCursor(
        conversationId: UUID,
        in context: ModelContext
    ) throws -> MessagePromotionCursor {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId },
            sortBy: [
                SortDescriptor(\.updatedAt, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        fetch.fetchLimit = 1
        guard let message = try context.fetch(fetch).first else {
            return MessagePromotionCursor()
        }
        return MessagePromotionCursor(
            lastSyncTimestamp: message.updatedAt,
            lastMessageID: message.id
        )
    }

    static func applyPromotion(
        temp: TempMessageSnapshot,
        durable: MessageSnapshot,
        in context: ModelContext
    ) throws -> PromotionOutcome {
        var promotedIDs: [UUID] = []

        let messageFetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == durable.id })
        if let existing = try context.fetch(messageFetch).first {
            let didChange = try update(existing, with: durable, in: context)
            if didChange {
                promotedIDs.append(durable.id)
            }
        } else {
            let model = durable.toModel()
            if model.seq <= 0 {
                model.seq = try normalizedSequence(
                    candidate: model.seq,
                    conversationId: model.conversationId,
                    in: context
                )
            }
            context.insert(model)
            promotedIDs.append(durable.id)
        }

        let tempId = temp.id
        let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == tempId })
        if let record = try context.fetch(tempFetch).first {
            context.delete(record)
        }

        return PromotionOutcome(promotedIDs: promotedIDs)
    }

    static func update(
        _ message: Message,
        with snapshot: MessageSnapshot,
        in context: ModelContext
    ) throws -> Bool {
        var didChange = false

        if message.conversationId != snapshot.conversationId {
            message.conversationId = snapshot.conversationId
            didChange = true
        }

        if message.seq != snapshot.seq {
            message.seq = snapshot.seq
            didChange = true
        }

        if message.seq <= 0 {
            let normalized = try normalizedSequence(
                candidate: message.seq,
                conversationId: message.conversationId,
                in: context
            )
            if message.seq != normalized {
                message.seq = normalized
                didChange = true
            }
        }

        if message.isDeleted != snapshot.isDeleted {
            message.isDeleted = snapshot.isDeleted
            didChange = true
        }

        if message.role != snapshot.role {
            message.role = snapshot.role
            didChange = true
        }

        if message.text != snapshot.text {
            message.text = snapshot.text
            didChange = true
        }

        if message.createdAt != snapshot.createdAt {
            message.createdAt = snapshot.createdAt
            didChange = true
        }

        if message.updatedAt != snapshot.updatedAt {
            message.updatedAt = snapshot.updatedAt
            didChange = true
        }

        return didChange
    }

    static func normalizedSequence(
        candidate: Int,
        conversationId: UUID,
        in context: ModelContext
    ) throws -> Int {
        let highest = try highestSequence(
            for: conversationId,
            in: context
        )
        if candidate > highest {
            return candidate
        }
        return highest + 1
    }

    static func highestSequence(
        for conversationId: UUID,
        in context: ModelContext
    ) throws -> Int {
        var fetch = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversationId == conversationId && $0.isDeleted == false },
            sortBy: [SortDescriptor(\.seq, order: .reverse)]
        )
        fetch.fetchLimit = 1
        return try context.fetch(fetch).first?.seq ?? 0
    }
}
