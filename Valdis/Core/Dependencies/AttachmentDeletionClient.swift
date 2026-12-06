import Foundation
import IssueReporting

struct AttachmentDeletionClient: Sendable {
    var deleteMany: @Sendable (_ ids: [UUID]) async throws -> Void
}

extension AttachmentDeletionClient {
    static func live(storageAttachments: StorageAttachmentsClient) -> Self {
        Self(
            deleteMany: { ids in
                try await storageAttachments.deleteManyWithFiles(ids)
            }
        )
    }

    static let unimplemented = Self(
        deleteMany: { _ in
            reportIssue("AttachmentDeletionClient.deleteMany is unimplemented")
        }
    )
}
