import Foundation

struct HistorySyncCursor: Equatable, Sendable, Codable {
    var lastUpdatedAt: Date
    var lastMessageID: UUID?

    init(
        lastUpdatedAt: Date = Date(timeIntervalSince1970: 0),
        lastMessageID: UUID? = nil
    ) {
        self.lastUpdatedAt = lastUpdatedAt
        self.lastMessageID = lastMessageID
    }
}

extension HistorySyncCursor {
    private enum CodingKeys: String, CodingKey {
        case lastUpdatedAt = "last_sync_at"
        case lastMessageID = "last_message_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.lastUpdatedAt = try container.decode(Date.self, forKey: .lastUpdatedAt)
        self.lastMessageID = try container.decodeIfPresent(UUID.self, forKey: .lastMessageID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lastUpdatedAt, forKey: .lastUpdatedAt)
        if let lastMessageID {
            try container.encode(lastMessageID, forKey: .lastMessageID)
        }
    }
}

extension HistorySyncCursor {
    func isLexicographicallyBefore(_ other: HistorySyncCursor) -> Bool {
        if lastUpdatedAt != other.lastUpdatedAt {
            return lastUpdatedAt < other.lastUpdatedAt
        }

        let lhsIdentifier = lastMessageID?.uuidString.lowercased() ?? ""
        let rhsIdentifier = other.lastMessageID?.uuidString.lowercased() ?? ""
        return lhsIdentifier < rhsIdentifier
    }

    func isLexicographicallyAfter(_ other: HistorySyncCursor) -> Bool {
        other.isLexicographicallyBefore(self)
    }
}

enum HistorySyncEvent: Equatable, Sendable {
    case mutation(HistorySyncMutation)
    case cursorAdvanced(HistorySyncCursor)
    case completed
    case failure(HistorySyncError)
}

extension Array where Element == HistorySyncEvent {
    func sortedForHydration() -> [HistorySyncEvent] {
        var conversationEntries: [HistoryHydrationConversationEntry] = []
        var conversationIndices: [Int] = []

        var messageEntries: [HistoryHydrationMessageEntry] = []
        var messageIndices: [Int] = []

        for (index, event) in self.enumerated() {
            guard case .mutation(let mutation) = event else { continue }

            if let conversationEntry = HistoryHydrationConversationEntry(mutation: mutation) {
                conversationEntries.append(conversationEntry)
                conversationIndices.append(index)
                continue
            }

            if let messageEntry = HistoryHydrationMessageEntry(mutation: mutation) {
                messageEntries.append(messageEntry)
                messageIndices.append(index)
            }
        }

        conversationEntries.sort()
        messageEntries.sort()

        var orderedEvents: [HistorySyncEvent] = self

        for (position, entry) in conversationEntries.enumerated() {
            let targetIndex = conversationIndices[position]
            orderedEvents[targetIndex] = .mutation(entry.mutation)
        }

        for (position, entry) in messageEntries.enumerated() {
            let targetIndex = messageIndices[position]
            orderedEvents[targetIndex] = .mutation(entry.mutation)
        }

        return orderedEvents
    }
}

enum HistorySyncMutation: Equatable, Sendable {
    case upsertConversation(ConversationSnapshot)
    case upsertMessage(MessageSnapshot)
    case deleteConversation(UUID)
    case deleteMessage(UUID)
    case promoteConversation(temp: TempConversationSnapshot, durable: ConversationSnapshot)
    case promoteMessage(temp: TempMessageSnapshot, durable: MessageSnapshot)
}

struct HistorySyncError: Equatable, Sendable {
    var message: String
    var details: [String: String]

    init(message: String, details: [String: String] = [:]) {
        self.message = message
        self.details = details
    }
}

private struct HistoryHydrationConversationEntry: Comparable {
    var mutation: HistorySyncMutation
    var updatedAt: Date
    var identifier: UUID

    init?(mutation: HistorySyncMutation) {
        switch mutation {
        case let .upsertConversation(snapshot):
            self.mutation = mutation
            updatedAt = snapshot.lastActivityAt
            identifier = snapshot.id

        case let .promoteConversation(_, durable):
            self.mutation = mutation
            updatedAt = durable.lastActivityAt
            identifier = durable.id

        case let .deleteConversation(identifier):
            self.mutation = mutation
            updatedAt = .distantPast
            self.identifier = identifier

        default:
            return nil
        }
    }

    static func < (lhs: HistoryHydrationConversationEntry, rhs: HistoryHydrationConversationEntry) -> Bool {
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt
        }

        return lhs.identifier.uuidString.lowercased() < rhs.identifier.uuidString.lowercased()
    }
}

private struct HistoryHydrationMessageEntry: Comparable {
    var mutation: HistorySyncMutation
    var createdAt: Date
    var sequence: Int
    var identifier: UUID

    init?(mutation: HistorySyncMutation) {
        switch mutation {
        case let .upsertMessage(snapshot):
            self.mutation = mutation
            createdAt = snapshot.createdAt
            sequence = snapshot.seq
            identifier = snapshot.id

        case let .promoteMessage(_, durable):
            self.mutation = mutation
            createdAt = durable.createdAt
            sequence = durable.seq
            identifier = durable.id

        case let .deleteMessage(identifier):
            self.mutation = mutation
            // Treat delete mutations as the newest events so they remain after any
            // corresponding upserts in the hydration ordering.
            createdAt = .distantFuture
            sequence = Int.max
            self.identifier = identifier

        default:
            return nil
        }
    }

    static func < (lhs: HistoryHydrationMessageEntry, rhs: HistoryHydrationMessageEntry) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }

        if lhs.sequence != rhs.sequence {
            return lhs.sequence < rhs.sequence
        }

        return lhs.identifier.uuidString.lowercased() < rhs.identifier.uuidString.lowercased()
    }
}
