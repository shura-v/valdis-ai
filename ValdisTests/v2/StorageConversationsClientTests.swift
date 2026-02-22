import XCTest
@testable import Valdis

final class StorageConversationsClientTests: XCTestCase {
    func testListOrderedByActivityReturnsDurableConversationsSorted() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)

        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_700_000_100)
        let idA = UUID()
        let idB = UUID()

        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: idA,
                title: "A",
                createdAt: earlier,
                lastActivityAt: earlier,
                state: .idle,
                isDeleted: false
            )
        )
        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: idB,
                title: "B",
                createdAt: later,
                lastActivityAt: later,
                state: .idle,
                isDeleted: false
            )
        )

        let snapshots = try await storageClient.conversations.listOrderedByActivity()
        XCTAssertEqual(snapshots.map(\.id), [idB, idA])
    }

    func testListOrderedByActivitySkipsSoftDeletedConversations() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)

        let timestamp = Date(timeIntervalSince1970: 1_700_100_000)
        let id = UUID()

        try await storage.conversations.upsert(
            ConversationSnapshot(
                id: id,
                title: "Durable",
                createdAt: timestamp,
                lastActivityAt: timestamp,
                state: .idle,
                isDeleted: false
            )
        )
        _ = try await storageClient.conversations.delete(id)

        let snapshots = try await storageClient.conversations.listOrderedByActivity()
        XCTAssertFalse(snapshots.contains { $0.id == id })
    }
}
