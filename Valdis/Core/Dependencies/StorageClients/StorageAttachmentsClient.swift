import Foundation
import XCTestDynamicOverlay

struct StorageAttachmentsClient: Sendable {
    var snapshot: @Sendable (UUID) async throws -> AttachmentSnapshot?
    var snapshots: @Sendable ([UUID]) async throws -> [AttachmentSnapshot]
    var upsert: @Sendable (AttachmentSnapshot) async throws -> Void
    var delete: @Sendable (UUID) async throws -> Void
    var deleteMany: @Sendable ([UUID]) async throws -> Void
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
            }
        )
    }

    static var unimplemented: Self {
        Self(
            snapshot: { _ in
                XCTFail("StorageAttachmentsClient.snapshot is unimplemented")
                return nil
            },
            snapshots: { _ in
                XCTFail("StorageAttachmentsClient.snapshots is unimplemented")
                return []
            },
            upsert: { _ in
                XCTFail("StorageAttachmentsClient.upsert is unimplemented")
            },
            delete: { _ in
                XCTFail("StorageAttachmentsClient.delete is unimplemented")
            },
            deleteMany: { _ in
                XCTFail("StorageAttachmentsClient.deleteMany is unimplemented")
            }
        )
    }
}
