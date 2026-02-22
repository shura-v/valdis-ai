import Foundation

internal struct MessagePayload {
    internal var id: UUID
    internal var conversationId: UUID
    internal var seq: Int
    internal var isDeleted: Bool
    internal var role: MessageRole
    internal var kind: MessageKind
    internal var text: String
    internal var attachmentIDs: [UUID]
    internal var createdAt: Date
    internal var updatedAt: Date
}
