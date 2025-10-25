import XCTest
@testable import Valdis

final class HistorySyncStateClientTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        temporaryDirectory = directory
    }

    override func tearDownWithError() throws {
        if let directory = temporaryDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectory = nil
        try super.tearDownWithError()
    }

    func testLoadCursorWhenFileMissingReturnsDefaultCursor() async throws {
        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )
        let conversationID = UUID()

        let cursor = await client.loadCursor(for: conversationID)

        XCTAssertEqual(cursor.lastUpdatedAt, .distantPast)
        XCTAssertNil(cursor.lastMessageID)
    }

    func testSaveCursorPersistsAndLoadsFromDisk() async throws {
        let conversationID = UUID()
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000), lastMessageID: UUID())

        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )
        try await client.saveCursor(cursor, for: conversationID)

        let rehydrated = await client.loadCursor(for: conversationID)
        XCTAssertEqual(rehydrated.lastUpdatedAt, cursor.lastUpdatedAt)
        XCTAssertEqual(rehydrated.lastMessageID, cursor.lastMessageID)

        let secondClient = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )
        let secondLoad = await secondClient.loadCursor(for: conversationID)
        XCTAssertEqual(secondLoad.lastUpdatedAt, cursor.lastUpdatedAt)
        XCTAssertEqual(secondLoad.lastMessageID, cursor.lastMessageID)
    }

    func testRemoveCursorDeletesEntry() async throws {
        let conversationID = UUID()
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(), lastMessageID: UUID())

        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )
        try await client.saveCursor(cursor, for: conversationID)
        try await client.removeCursor(for: conversationID)

        let loaded = await client.loadCursor(for: conversationID)
        XCTAssertEqual(loaded.lastUpdatedAt, .distantPast)
        XCTAssertNil(loaded.lastMessageID)
    }

    func testCorruptedStateIsQuarantined() async throws {
        let conversationID = UUID()
        let syncDirectory = temporaryDirectory.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: true, attributes: nil)
        let originalStateURL = syncDirectory.appendingPathComponent("state.json", isDirectory: false)
        try Data("{ not json }".utf8).write(to: originalStateURL)

        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )

        let cursor = await client.loadCursor(for: conversationID)

        XCTAssertEqual(cursor.lastUpdatedAt, .distantPast)
        XCTAssertNil(cursor.lastMessageID)

        let contents = try FileManager.default.contentsOfDirectory(at: syncDirectory, includingPropertiesForKeys: nil)
        let quarantinedFiles = contents.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix("state.") && name.hasSuffix(".corrupted.json")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: originalStateURL.path))
        XCTAssertEqual(quarantinedFiles.count, 1)
    }

    func testResetStateRemovesFile() async throws {
        let conversationID = UUID()
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(), lastMessageID: UUID())

        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )

        try await client.saveCursor(cursor, for: conversationID)

        let stateURL = temporaryDirectory
            .appendingPathComponent("sync", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)

        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.path))

        try await client.resetState()

        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))

        let reloaded = await client.loadCursor(for: conversationID)
        XCTAssertEqual(reloaded.lastUpdatedAt, .distantPast)
        XCTAssertNil(reloaded.lastMessageID)
    }
}
