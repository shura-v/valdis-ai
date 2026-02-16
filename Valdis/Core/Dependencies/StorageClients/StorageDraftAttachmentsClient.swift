import Foundation
import XCTestDynamicOverlay

struct StorageDraftAttachmentsClient: Sendable {
    var snapshot: @Sendable (UUID) async throws -> DraftAttachmentSnapshot?
    var snapshots: @Sendable ([UUID]) async throws -> [DraftAttachmentSnapshot]
    var upsert: @Sendable (DraftAttachmentSnapshot) async throws -> Void
    var delete: @Sendable (UUID) async throws -> Void
    var deleteMany: @Sendable ([UUID]) async throws -> Void
}

extension StorageDraftAttachmentsClient {
    func deleteManyWithFiles(_ ids: [UUID]) async throws {
        guard ids.isEmpty == false else { return }
        let records = try await snapshots(ids)
        try await deleteMany(ids)
        DraftAttachmentFileCleanup.removeFiles(for: records)
    }

    static func live(storage: Storage) -> Self {
        Self(
            snapshot: { id in
                try await storage.draftAttachments.snapshot(id)
            },
            snapshots: { ids in
                try await storage.draftAttachments.snapshots(ids: ids)
            },
            upsert: { snapshot in
                try await storage.draftAttachments.upsert(snapshot)
            },
            delete: { id in
                try await storage.draftAttachments.delete(id)
            },
            deleteMany: { ids in
                try await storage.draftAttachments.delete(ids: ids)
            }
        )
    }

    static var unimplemented: Self {
        Self(
            snapshot: { _ in
                XCTFail("StorageDraftAttachmentsClient.snapshot is unimplemented")
                return nil
            },
            snapshots: { _ in
                XCTFail("StorageDraftAttachmentsClient.snapshots is unimplemented")
                return []
            },
            upsert: { _ in
                XCTFail("StorageDraftAttachmentsClient.upsert is unimplemented")
            },
            delete: { _ in
                XCTFail("StorageDraftAttachmentsClient.delete is unimplemented")
            },
            deleteMany: { _ in
                XCTFail("StorageDraftAttachmentsClient.deleteMany is unimplemented")
            }
        )
    }
}
