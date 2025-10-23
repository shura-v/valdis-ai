import Foundation

/// Represents a queued conversation command that can be replayed after reconnects.
enum ConversationOp: Equatable, Sendable {
    /// Creates a conversation with the client-generated identifier and optional title.
    case create(id: UUID, title: String?)
    /// Updates the conversation title for the specified conversation identifier.
    case edit(id: UUID, title: String?)
    /// Deletes the conversation identified by the client-provided identifier.
    case delete(id: UUID)

    /// The client-generated identifier associated with the operation.
    var conversationID: UUID {
        switch self {
        case let .create(id, _):
            return id
        case let .edit(id, _):
            return id
        case let .delete(id):
            return id
        }
    }
}
