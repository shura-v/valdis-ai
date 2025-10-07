import Foundation

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable, Equatable {
        case user
        case assistant
    }

    enum State: String, Codable, Equatable {
        case streaming
        case complete
        case error
        case cancelled
    }

    let id: UUID
    let conversationId: UUID
    let role: Role
    var text: String
    var state: State
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        conversationId: UUID,
        role: Role,
        text: String,
        state: State,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.text = text
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
