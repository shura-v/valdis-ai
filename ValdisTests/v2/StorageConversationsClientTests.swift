import XCTest
@testable import Valdis

final class StorageConversationsClientTests: XCTestCase {
    func testListOrderedByActivityReturnsDurableOnly() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)

        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = Date(timeIntervalSince1970: 1_700_000_100)

        let durable = ConversationSnapshot(
            id: UUID(),
            title: "Durable",
            createdAt: earlier,
            lastActivityAt: earlier,
            state: .idle,
            isDeleted: false
        )
        try await storage.conversations.upsert(durable)

        let temp = TempConversationSnapshot(
            id: UUID(),
            title: "Temp",
            createdAt: later,
            lastActivityAt: later,
            state: .streaming
        )
        try await storage.tempConversations.create(temp)

        let snapshots = try await storageClient.conversations.listOrderedByActivity()
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].id, durable.id)
    }

    func testListOrderedByActivityIgnoresTempDuplicates() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)

        let timestamp = Date(timeIntervalSince1970: 1_700_100_000)
        let identifier = UUID()

        let durable = ConversationSnapshot(
            id: identifier,
            title: "Primary",
            createdAt: timestamp,
            lastActivityAt: timestamp,
            state: .idle,
            isDeleted: false
        )
        try await storage.conversations.upsert(durable)

        let temp = TempConversationSnapshot(
            id: identifier,
            title: "Temp",
            createdAt: timestamp,
            lastActivityAt: timestamp,
            state: .streaming
        )
        try await storage.tempConversations.create(temp)

        let snapshots = try await storageClient.conversations.listOrderedByActivity()
        XCTAssertEqual(snapshots.map(\.id), [identifier])
        XCTAssertEqual(snapshots.first?.title, durable.title)
    }

    func testListOrderedByActivityPrefersDurableForDuplicateIdentifiers() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let storageClient = StorageClient.live(storage: storage)

        let identifier = UUID()
        let durableCreatedAt = Date(timeIntervalSince1970: 1_700_200_000)
        let durableLastActivity = Date(timeIntervalSince1970: 1_700_200_100)
        let tempLastActivity = Date(timeIntervalSince1970: 1_700_200_200)

        let durable = ConversationSnapshot(
            id: identifier,
            title: "Durable",
            createdAt: durableCreatedAt,
            lastActivityAt: durableLastActivity,
            state: .idle,
            isDeleted: false
        )
        try await storage.conversations.upsert(durable)

        let temp = TempConversationSnapshot(
            id: identifier,
            title: "Temp",
            createdAt: durableCreatedAt,
            lastActivityAt: tempLastActivity,
            state: .streaming
        )
        try await storage.tempConversations.create(temp)

        let snapshots = try await storageClient.conversations.listOrderedByActivity()
        XCTAssertEqual(snapshots.map(\.id), [identifier])
        XCTAssertEqual(snapshots.first?.title, durable.title)
        XCTAssertEqual(snapshots.first?.lastActivityAt, durableLastActivity)
    }
}
