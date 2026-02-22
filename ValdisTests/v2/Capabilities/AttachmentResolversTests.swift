import ComposableArchitecture
import XCTest
@testable import Valdis

final class AttachmentBinaryResolverTests: XCTestCase {
    func testResolverResolvesInAttachmentIDsOrder() async throws {
        let rootURL = makeTempDirectory()
        let firstID = UUID()
        let secondID = UUID()
        let firstPath = "images/\(firstID.uuidString.lowercased()).jpg"
        let secondPath = "images/\(secondID.uuidString.lowercased()).png"
        let firstBytes = Data("first-image".utf8)
        let secondBytes = Data("second-image".utf8)
        try writeFile(rootURL: rootURL, relativePath: firstPath, bytes: firstBytes)
        try writeFile(rootURL: rootURL, relativePath: secondPath, bytes: secondBytes)

        let snapshotsByID: [UUID: AttachmentSnapshot] = [
            firstID: .init(
                id: firstID,
                mimeType: "image/jpeg",
                width: 10,
                height: 20,
                byteSize: Int64(firstBytes.count),
                originalRelativePath: firstPath,
                createdAt: Date()
            ),
            secondID: .init(
                id: secondID,
                mimeType: "image/png",
                width: 30,
                height: 40,
                byteSize: Int64(secondBytes.count),
                originalRelativePath: secondPath,
                createdAt: Date()
            )
        ]

        let storage = makeStorageAttachmentsClient(snapshotsByID: snapshotsByID)
        let resolver = AttachmentBinaryResolver.live(
            storageAttachments: storage,
            attachmentsRootURL: { rootURL }
        )

        let resolved = try await resolver.resolve([secondID, firstID])

        XCTAssertEqual(resolved.map(\.id), [secondID, firstID])
        XCTAssertEqual(resolved.map(\.kind), [.image, .image])
        XCTAssertEqual(resolved.map(\.mimeType), ["image/png", "image/jpeg"])
        XCTAssertEqual(resolved[0].bytes, secondBytes)
        XCTAssertEqual(resolved[1].bytes, firstBytes)
        XCTAssertEqual(
            resolved.map(\.fileURL),
            [
                rootURL.appendingPathComponent(secondPath, isDirectory: false),
                rootURL.appendingPathComponent(firstPath, isDirectory: false)
            ]
        )
    }

    func testResolverThrowsOnMissingAttachment() async throws {
        let missingID = UUID()
        let rootURL = makeTempDirectory()
        let storage = makeStorageAttachmentsClient(snapshotsByID: [:])
        let resolver = AttachmentBinaryResolver.live(
            storageAttachments: storage,
            attachmentsRootURL: { rootURL }
        )

        do {
            _ = try await resolver.resolve([missingID])
            XCTFail("Expected missing attachment error")
        } catch let error as AttachmentBinaryResolverError {
            XCTAssertEqual(error, .attachmentNotFound(missingID))
        }
    }

    func testResolverDoesNotShortCircuitAcrossRequests() async throws {
        let rootURL = makeTempDirectory()
        let attachmentID = UUID()
        let relativePath = "images/\(attachmentID.uuidString.lowercased()).jpg"
        let bytes = Data("image-payload".utf8)
        try writeFile(rootURL: rootURL, relativePath: relativePath, bytes: bytes)

        let snapshotsCalls = LockIsolated(0)
        let bytesLoadCalls = LockIsolated(0)

        let storage = StorageAttachmentsClient(
            snapshot: { _ in nil },
            snapshots: { ids in
                snapshotsCalls.withValue { $0 += 1 }
                return ids.map { id in
                    AttachmentSnapshot(
                        id: id,
                        mimeType: "image/jpeg",
                        width: 10,
                        height: 10,
                        byteSize: Int64(bytes.count),
                        originalRelativePath: relativePath,
                        createdAt: Date()
                    )
                }
            },
            upsert: { _ in },
            delete: { _ in },
            deleteMany: { _ in },
            assignConversation: { _, _ in }
        )

        let resolver = AttachmentBinaryResolver.live(
            storageAttachments: storage,
            attachmentsRootURL: { rootURL },
            loadBytes: { url in
                bytesLoadCalls.withValue { $0 += 1 }
                return try Data(contentsOf: url)
            }
        )

        _ = try await resolver.resolve([attachmentID])
        _ = try await resolver.resolve([attachmentID])

        XCTAssertEqual(snapshotsCalls.withValue { $0 }, 2)
        XCTAssertEqual(bytesLoadCalls.withValue { $0 }, 2)
    }
}

private extension AttachmentBinaryResolverTests {
    func makeStorageAttachmentsClient(
        snapshotsByID: [UUID: AttachmentSnapshot]
    ) -> StorageAttachmentsClient {
        StorageAttachmentsClient(
            snapshot: { id in snapshotsByID[id] },
            snapshots: { ids in ids.compactMap { snapshotsByID[$0] } },
            upsert: { _ in },
            delete: { _ in },
            deleteMany: { _ in },
            assignConversation: { _, _ in }
        )
    }

    func makeTempDirectory() -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    func writeFile(rootURL: URL, relativePath: String, bytes: Data) throws {
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let parentURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true
        )
        try bytes.write(to: fileURL, options: .atomic)
    }
}
