import Foundation

/// UI-friendly representation of a message streamed from the server.
/// Mirrors the server `MessageDTO` but keeps naming tailored for SwiftUI.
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
    let createdAt: Date
    var updatedAt: Date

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

extension ChatMessage {
    init(dto: MessageDTO) {
        self.init(
            id: dto.id,
            conversationId: dto.conversationId,
            role: ChatMessage.Role(rawValue: dto.role.rawValue) ?? .assistant,
            text: dto.text,
            state: ChatMessage.State(rawValue: dto.state.rawValue) ?? .streaming,
            createdAt: dto.createdAt,
            updatedAt: dto.updatedAt
        )
    }

    func updating(from dto: MessageDTO) -> ChatMessage {
        ChatMessage(
            id: dto.id,
            conversationId: dto.conversationId,
            role: ChatMessage.Role(rawValue: dto.role.rawValue) ?? self.role,
            text: dto.text,
            state: ChatMessage.State(rawValue: dto.state.rawValue) ?? self.state,
            createdAt: dto.createdAt,
            updatedAt: dto.updatedAt
        )
    }
}
