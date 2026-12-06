import Foundation
import IssueReporting

struct ConversationDeletionClient: Sendable {
    var deleteConversation: @Sendable (_ id: UUID) async throws -> ConversationSnapshot?
    var applyRemoteDeletion: @Sendable (_ id: UUID) async throws -> Void
}

extension ConversationDeletionClient {
    static func live(
        conversations: ConversationsClient,
        messages: MessageDeletionClient
    ) -> Self {
        Self(
            deleteConversation: { id in
                guard let snapshot = try await conversations.delete(id) else {
                    return nil
                }
                try await messages.deleteConversationMessages(snapshot.id)
                return snapshot
            },
            applyRemoteDeletion: { id in
                _ = try await conversations.delete(id)
                try await messages.deleteConversationMessages(id)
            }
        )
    }

    static let unimplemented = Self(
        deleteConversation: { _ in
            reportIssue("ConversationDeletionClient.deleteConversation is unimplemented")
            return nil
        },
        applyRemoteDeletion: { _ in
            reportIssue("ConversationDeletionClient.applyRemoteDeletion is unimplemented")
        }
    )
}
