import XCTest
@testable import Valdis

final class AttachmentOutputStorageTests: XCTestCase {
    func testPersistImagesRollsBackOnPartialFailure() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let baseClient = StorageAttachmentsClient.live(storage: storage)
        let upsertCount = LockedValue(0)

        let client = StorageAttachmentsClient(
            snapshot: { id in
                try await baseClient.snapshot(id)
            },
            snapshots: { ids in
                try await baseClient.snapshots(ids)
            },
            upsert: { snapshot in
                let attempt = upsertCount.withValue { value in
                    value += 1
                    return value
                }
                if attempt == 2 {
                    throw TestError.injectedFailure
                }
                try await baseClient.upsert(snapshot)
            },
            delete: { id in
                try await baseClient.delete(id)
            },
            deleteMany: { ids in
                try await baseClient.deleteMany(ids)
            },
            assignConversation: { ids, conversationID in
                try await baseClient.assignConversation(ids, conversationID)
            }
        )

        let conversationID = UUID()
        let firstID = UUID()
        let secondID = UUID()
        let pngBytes = Data(base64Encoded: Self.onePixelPngBase64)!

        do {
            _ = try await AttachmentOutputStorage.persistImages(
                [
                    .init(bytes: pngBytes, attachmentID: firstID),
                    .init(bytes: pngBytes, attachmentID: secondID),
                ],
                conversationID: conversationID,
                createdAt: Date(),
                storageAttachments: client
            )
            XCTFail("Expected injected failure")
        } catch TestError.injectedFailure {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let firstSnapshot = try await baseClient.snapshot(firstID)
        let secondSnapshot = try await baseClient.snapshot(secondID)
        XCTAssertNil(firstSnapshot)
        XCTAssertNil(secondSnapshot)

        let rootURL = try XCTUnwrap(AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false))
        let firstFileURL = rootURL.appendingPathComponent("images/\(firstID.uuidString.lowercased()).png")
        let secondFileURL = rootURL.appendingPathComponent("images/\(secondID.uuidString.lowercased()).png")
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstFileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondFileURL.path))
    }

    private enum TestError: Error {
        case injectedFailure
    }

    private static let onePixelPngBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO7+0uoAAAAASUVORK5CYII="
}
