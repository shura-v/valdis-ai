import XCTest
import SwiftData
@testable import Valdis

final class MessageStoreTests: XCTestCase {
    private func makeStorage() throws -> Storage {
        try Storage.makeInMemoryTestStorage()
    }

    func testPromoteMessageInsertsDurableDeletesTempAndAdvancesCursor() async throws {
        let storage = try makeStorage()
        let store = MessageStore(modelContainer: storage.modelContainer)

        let conversationID = UUID()
        let messageID = UUID()
        let now = Date()

        let tempSnapshot = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .assistant,
            text: "temp",
            createdAt: now,
            updatedAt: now,
            isAcknowledged: false
        )
        try await storage.tempMessages.create(tempSnapshot)

        let durableSnapshot = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "durable",
            createdAt: now,
            updatedAt: now
        )

        let result = try await store.promote(temp: tempSnapshot, durable: durableSnapshot)

        XCTAssertEqual(result.promotedMessageIDs, [messageID])
        XCTAssertTrue(result.didAdvanceCursor)
        XCTAssertEqual(result.cursor.lastSyncTimestamp, now)
        XCTAssertEqual(result.cursor.lastMessageID, messageID)

        let context = ModelContext(storage.modelContainer)
        let fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageID })
        let durableRecords = try context.fetch(fetch)
        XCTAssertEqual(durableRecords.count, 1)
        XCTAssertEqual(durableRecords.first?.text, "durable")

        let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == messageID })
        XCTAssertTrue(try context.fetch(tempFetch).isEmpty)
    }

    func testIdempotentPromotionDoesNotAdvanceCursor() async throws {
        let storage = try makeStorage()
        let store = MessageStore(modelContainer: storage.modelContainer)

        let conversationID = UUID()
        let messageID = UUID()
        let timestamp = Date()

        let durableSnapshot = MessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "acknowledged",
            createdAt: timestamp,
            updatedAt: timestamp
        )
        try await storage.messages.upsert(durableSnapshot)

        let tempSnapshot = TempMessageSnapshot(
            id: messageID,
            conversationId: conversationID,
            role: .assistant,
            text: "acknowledged",
            createdAt: timestamp,
            updatedAt: timestamp,
            isAcknowledged: true
        )
        try await storage.tempMessages.create(tempSnapshot)

        let result = try await store.promote(temp: tempSnapshot, durable: durableSnapshot)

        XCTAssertEqual(result.promotedMessageIDs, [])
        XCTAssertFalse(result.didAdvanceCursor)
        XCTAssertEqual(result.cursor.lastSyncTimestamp, timestamp)
        XCTAssertEqual(result.cursor.lastMessageID, messageID)

        let context = ModelContext(storage.modelContainer)
        let tempFetch = FetchDescriptor<TempMessage>(predicate: #Predicate { $0.id == messageID })
        XCTAssertTrue(try context.fetch(tempFetch).isEmpty)
    }

    func testCursorRemainsMonotonicWhenIncomingIsOlder() async throws {
        let storage = try makeStorage()
        let store = MessageStore(modelContainer: storage.modelContainer)

        let conversationID = UUID()
        let newMessageID = UUID()
        let existingTimestamp = Date(timeIntervalSince1970: 10_000)
        let olderTimestamp = Date(timeIntervalSince1970: 1_000)

        let existingSnapshot = MessageSnapshot(
            id: newMessageID,
            conversationId: conversationID,
            seq: 1,
            isDeleted: false,
            role: .assistant,
            text: "newer",
            createdAt: existingTimestamp,
            updatedAt: existingTimestamp
        )
        try await storage.messages.upsert(existingSnapshot)

        let olderMessageID = UUID()
        let tempSnapshot = TempMessageSnapshot(
            id: olderMessageID,
            conversationId: conversationID,
            role: .assistant,
            text: "older",
            createdAt: olderTimestamp,
            updatedAt: olderTimestamp,
            isAcknowledged: true
        )
        try await storage.tempMessages.create(tempSnapshot)

        let durableSnapshot = MessageSnapshot(
            id: olderMessageID,
            conversationId: conversationID,
            seq: 2,
            isDeleted: false,
            role: .assistant,
            text: "older",
            createdAt: olderTimestamp,
            updatedAt: olderTimestamp
        )

        let result = try await store.promote(temp: tempSnapshot, durable: durableSnapshot)

        XCTAssertEqual(result.promotedMessageIDs, [olderMessageID])
        XCTAssertFalse(result.didAdvanceCursor)
        XCTAssertEqual(result.cursor.lastSyncTimestamp, existingTimestamp)
        XCTAssertEqual(result.cursor.lastMessageID, newMessageID)

        let context = ModelContext(storage.modelContainer)
        let durableFetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == olderMessageID })
        XCTAssertEqual(try context.fetch(durableFetch).count, 1)
    }
}
