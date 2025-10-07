import Foundation

struct MessageDTO: Codable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    enum State: String, Codable {
        case streaming
        case complete
        case error
        case cancelled
    }

    let id: UUID
    let conversationId: UUID
    let role: Role
    let text: String
    let state: State
    let createdAt: Date
    let updatedAt: Date

    init(
        id: UUID,
        conversationId: UUID,
        role: Role,
        text: String,
        state: State,
        createdAt: Date,
        updatedAt: Date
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

extension MessageDTO {
    init(snapshot: MessageSnapshot) {
        self.init(
            id: snapshot.id,
            conversationId: snapshot.conversationId,
            role: MessageDTO.Role(rawValue: snapshot.role.rawValue) ?? .assistant,
            text: snapshot.text,
            state: MessageDTO.State(rawValue: snapshot.state.rawValue) ?? .streaming,
            createdAt: snapshot.createdAt,
            updatedAt: snapshot.updatedAt
        )
    }
}

extension MessageDTO {
    enum CodingKeys: String, CodingKey {
        case id
        case conversationId = "conversation_id"
        case role
        case text
        case state
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}
