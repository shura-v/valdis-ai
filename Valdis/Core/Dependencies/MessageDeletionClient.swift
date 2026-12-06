import Foundation
import IssueReporting

struct MessageDeletionClient: Sendable {
    var deleteMessage: @Sendable (_ id: UUID) async throws -> Void
    var deleteConversationMessages: @Sendable (_ conversationId: UUID) async throws -> Void
}

extension MessageDeletionClient {
    static func live(
        messages: MessagesClient,
        attachments _: AttachmentDeletionClient
    ) -> Self {
        Self(
            deleteMessage: { id in
                let now = Date()
                try await messages.softDelete(id, now)
            },
            deleteConversationMessages: { conversationId in
                try await messages.deleteConversation(conversationId)
            }
        )
    }

    static let unimplemented = Self(
        deleteMessage: { _ in
            reportIssue("MessageDeletionClient.deleteMessage is unimplemented")
        },
        deleteConversationMessages: { _ in
            reportIssue("MessageDeletionClient.deleteConversationMessages is unimplemented")
        }
    )
}
