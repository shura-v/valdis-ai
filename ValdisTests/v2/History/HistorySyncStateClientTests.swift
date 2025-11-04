import Foundation
import Logging
import XCTest
@testable import Valdis

final class HistorySyncStateClientTests: XCTestCase {
    private var storage: Storage!
    private var historyStateRepo: HistoryStateRepo!

    override func setUpWithError() throws {
        try super.setUpWithError()
        storage = try Storage.makeInMemoryTestStorage()
        historyStateRepo = storage.historyState
    }

    override func tearDownWithError() throws {
        storage = nil
        historyStateRepo = nil
        try super.tearDownWithError()
    }

    private func makeClient(
        logger: Logger = Logger(label: "HistorySyncStateClientTests"),
        date: @escaping @Sendable () -> Date = Date.init
    ) -> HistorySyncStateClient {
        HistorySyncStateClient(
            historyStateRepo: historyStateRepo,
            logger: logger,
            dateProvider: date
        )
    }

    func testLoadCursorWhenEmptyReturnsDefaultCursor() async throws {
        let client = makeClient()
        let cursor = await client.loadCursor(for: UUID())
        XCTAssertEqual(cursor.lastUpdatedAt, Date(timeIntervalSince1970: 0))
        XCTAssertNil(cursor.lastMessageID)
    }

    func testSaveCursorPersistsAndReloads() async throws {
        let conversationID = UUID()
        let snapshotDate = Date(timeIntervalSince1970: 1_700_000_000)
        let cursor = HistorySyncCursor(lastUpdatedAt: snapshotDate, lastMessageID: UUID())
        let client = makeClient()

        try await client.saveCursor(cursor, for: conversationID)

        let rehydrated = await client.loadCursor(for: conversationID)
        XCTAssertEqual(rehydrated.lastUpdatedAt, snapshotDate)
        XCTAssertEqual(rehydrated.lastMessageID, cursor.lastMessageID)
    }

    func testRemoveCursorClearsState() async throws {
        let conversationID = UUID()
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(), lastMessageID: UUID())
        let client = makeClient()

        try await client.saveCursor(cursor, for: conversationID)
        try await client.removeCursor(for: conversationID)

        let loaded = await client.loadCursor(for: conversationID)
        XCTAssertEqual(loaded.lastUpdatedAt, Date(timeIntervalSince1970: 0))
        XCTAssertNil(loaded.lastMessageID)
    }

    func testResetStateRemovesAllEntries() async throws {
        let conversationID = UUID()
        let cursor = HistorySyncCursor(lastUpdatedAt: Date(), lastMessageID: UUID())
        let client = makeClient()

        try await client.saveCursor(cursor, for: conversationID)
        try await client.resetState()

        let loaded = await client.loadCursor(for: conversationID)
        XCTAssertEqual(loaded.lastUpdatedAt, Date(timeIntervalSince1970: 0))
        XCTAssertNil(loaded.lastMessageID)
    }

    func testInitialSyncFlagDefaultsToFalse() async throws {
        let client = makeClient()
        let conversationID = UUID()

        let flag = await client.hasCompletedInitialSync(for: conversationID)
        XCTAssertFalse(flag)
    }

    func testMarkInitialSyncCompletedPersistsFlag() async throws {
        let client = makeClient()
        let conversationID = UUID()

        try await client.markInitialSyncCompleted(for: conversationID)

        let flag = await client.hasCompletedInitialSync(for: conversationID)
        XCTAssertTrue(flag)
    }

    func testClearInitialSyncStateResetsFlag() async throws {
        let client = makeClient()
        let conversationID = UUID()

        try await client.markInitialSyncCompleted(for: conversationID)
        try await client.clearInitialSyncState(for: conversationID)

        let flag = await client.hasCompletedInitialSync(for: conversationID)
        XCTAssertFalse(flag)
    }

    func testLoggingCapturesLifecycleEvents() async throws {
        let recorder = LogRecorder()
        let logger = Logger(label: "HistorySyncStateClient") { _ in
            TestLogHandler(recorder: recorder)
        }
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_100)
        let client = makeClient(logger: logger, date: { fixedDate })
        let conversationID = UUID()

        _ = await client.loadCursor(for: conversationID)

        let cursor = HistorySyncCursor(lastUpdatedAt: fixedDate, lastMessageID: UUID())
        try await client.saveCursor(cursor, for: conversationID)

        let records = recorder.snapshot()
        XCTAssertEqual(records.map(\.message), ["sync_start", "cursor_advanced", "sync_success"])
        guard records.count == 3 else { return }

        XCTAssertEqual(records[0].metadata["consecutiveFailures"], .stringConvertible(0))
        XCTAssertEqual(records[0].metadata["timeSinceLastSuccess"], .string("unavailable"))
        let expectedMessageID = cursor.lastMessageID?.uuidString.uppercased() ?? "00000000-0000-0000-0000-000000000000"
        XCTAssertEqual(records[1].metadata["lastMessageID"], .string(expectedMessageID))
        XCTAssertEqual(records[1].metadata["consecutiveFailures"], .stringConvertible(0))
        XCTAssertEqual(records[2].metadata["timeSinceLastSuccess"], .stringConvertible(0.0))
    }
}

private final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [RecordedLogMessage] = []

    func record(_ entry: RecordedLogMessage) {
        lock.lock()
        messages.append(entry)
        lock.unlock()
    }

    func snapshot() -> [RecordedLogMessage] {
        lock.lock()
        let value = messages
        lock.unlock()
        return value
    }
}

private struct RecordedLogMessage: Equatable {
    var level: Logger.Level
    var message: String
    var metadata: Logger.Metadata
}

private final class TestLogHandler: LogHandler, @unchecked Sendable {
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .info
    private let recorder: LogRecorder

    init(recorder: LogRecorder) {
        self.recorder = recorder
    }

    subscript(metadataKey metadataKey: String) -> Logger.Metadata.Value? {
        get { metadata[metadataKey] }
        set { metadata[metadataKey] = newValue }
    }

    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String, file: String, function: String, line: UInt) {
        recorder.record(
            RecordedLogMessage(
                level: level,
                message: message.description,
                metadata: metadata ?? self.metadata
            )
        )
    }
}
