import Foundation
import IssueReporting

struct StorageAttachmentsClient: Sendable {
    var snapshot: @Sendable (UUID) async throws -> AttachmentSnapshot?
    var snapshots: @Sendable ([UUID]) async throws -> [AttachmentSnapshot]
    var upsert: @Sendable (AttachmentSnapshot) async throws -> Void
    var delete: @Sendable (UUID) async throws -> Void
    var deleteMany: @Sendable ([UUID]) async throws -> Void
    var assignConversation: @Sendable ([UUID], UUID) async throws -> Void

    init(
        snapshot: @escaping @Sendable (UUID) async throws -> AttachmentSnapshot?,
        snapshots: @escaping @Sendable ([UUID]) async throws -> [AttachmentSnapshot],
        upsert: @escaping @Sendable (AttachmentSnapshot) async throws -> Void,
        delete: @escaping @Sendable (UUID) async throws -> Void,
        deleteMany: @escaping @Sendable ([UUID]) async throws -> Void,
        assignConversation: @escaping @Sendable ([UUID], UUID) async throws -> Void = { _, _ in }
    ) {
        self.snapshot = snapshot
        self.snapshots = snapshots
        self.upsert = upsert
        self.delete = delete
        self.deleteMany = deleteMany
        self.assignConversation = assignConversation
    }
}

extension StorageAttachmentsClient {
    func deleteManyWithFiles(_ ids: [UUID]) async throws {
        guard ids.isEmpty == false else { return }
        let records = try await snapshots(ids)
        try await deleteMany(ids)
        AttachmentFileCleanup.removeFiles(for: records)
    }

    static func live(storage: Storage) -> Self {
        Self(
            snapshot: { id in
                try await storage.attachments.snapshot(id)
            },
            snapshots: { ids in
                try await storage.attachments.snapshots(ids: ids)
            },
            upsert: { snapshot in
                try await storage.attachments.upsert(snapshot)
            },
            delete: { id in
                try await storage.attachments.delete(id)
            },
            deleteMany: { ids in
                try await storage.attachments.delete(ids: ids)
            },
            assignConversation: { ids, conversationId in
                try await storage.attachments.assignConversation(ids: ids, conversationId: conversationId)
            }
        )
    }

    static var unimplemented: Self {
        Self(
            snapshot: { _ in
                reportIssue("StorageAttachmentsClient.snapshot is unimplemented")
                return nil
            },
            snapshots: { _ in
                reportIssue("StorageAttachmentsClient.snapshots is unimplemented")
                return []
            },
            upsert: { _ in
                reportIssue("StorageAttachmentsClient.upsert is unimplemented")
            },
            delete: { _ in
                reportIssue("StorageAttachmentsClient.delete is unimplemented")
            },
            deleteMany: { _ in
                reportIssue("StorageAttachmentsClient.deleteMany is unimplemented")
            },
            assignConversation: { _, _ in
                reportIssue("StorageAttachmentsClient.assignConversation is unimplemented")
            }
        )
    }
}
