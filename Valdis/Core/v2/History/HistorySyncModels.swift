import Foundation

struct HistorySyncCursor: Equatable, Sendable {
    var lastUpdatedAt: Date
    var lastMessageID: UUID?

    init(lastUpdatedAt: Date = .distantPast, lastMessageID: UUID? = nil) {
        self.lastUpdatedAt = lastUpdatedAt
        self.lastMessageID = lastMessageID
    }
}

enum HistorySyncEvent: Equatable, Sendable {
    case mutation(HistorySyncMutation)
    case cursorAdvanced(HistorySyncCursor)
    case completed
    case failure(HistorySyncError)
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
