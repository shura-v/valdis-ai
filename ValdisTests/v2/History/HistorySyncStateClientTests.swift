import Foundation
import Logging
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

        XCTAssertEqual(cursor.lastUpdatedAt, historySyncStateEpoch)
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

        let stateURL = temporaryDirectory
            .appendingPathComponent("sync", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
        let data = try Data(contentsOf: stateURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        let sync = try XCTUnwrap(json["sync"] as? [String: Any])
        let conversations = try XCTUnwrap(sync["conversations"] as? [String: Any])
        let entry = try XCTUnwrap(conversations[conversationID.uuidString.lowercased()] as? [String: Any])
        XCTAssertEqual(entry["lastMessageID"] as? String, cursor.lastMessageID?.uuidString.uppercased())
        let timestampString = try XCTUnwrap(entry["lastSyncTimestamp"] as? String)
        XCTAssertTrue(timestampString.contains("T"))
        XCTAssertTrue(timestampString.hasSuffix("Z"))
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
        XCTAssertEqual(loaded.lastUpdatedAt, historySyncStateEpoch)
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

        XCTAssertEqual(cursor.lastUpdatedAt, historySyncStateEpoch)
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
        XCTAssertEqual(reloaded.lastUpdatedAt, historySyncStateEpoch)
        XCTAssertNil(reloaded.lastMessageID)
    }

    func testVersionMismatchResetsState() async throws {
        let syncDirectory = temporaryDirectory.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: true, attributes: nil)
        let stateURL = syncDirectory.appendingPathComponent("state.json", isDirectory: false)
        let payload: [String: Any] = [
            "version": 0,
            "sync": [
                "conversations": [
                    UUID().uuidString.lowercased(): [
                        "lastSyncTimestamp": "2024-01-01T00:00:00.000Z",
                        "lastMessageID": "00000000-0000-0000-0000-000000000000"
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: stateURL)

        let conversationID = UUID()
        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory)
        )

        let cursor = await client.loadCursor(for: conversationID)
        XCTAssertEqual(cursor.lastUpdatedAt, historySyncStateEpoch)
        XCTAssertNil(cursor.lastMessageID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
    }

    func testLoggingCoversLifecycleEvents() async throws {
        let recorder = LogRecorder()
        let logger = Logger(label: "HistorySyncStateClient") { _ in
            TestLogHandler(recorder: recorder)
        }
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_100)
        let client = HistorySyncStateClient(
            fileManager: .default,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory),
            logger: logger,
            dateProvider: { fixedDate }
        )

        let conversationID = UUID()
        _ = await client.loadCursor(for: conversationID)

        let cursor = HistorySyncCursor(lastUpdatedAt: fixedDate, lastMessageID: UUID())
        try await client.saveCursor(cursor, for: conversationID)

        let records = recorder.snapshot()
        XCTAssertEqual(records.map(\.message), ["sync_start", "cursor_advanced", "sync_success"])

        guard records.count == 3 else { return }
        XCTAssertEqual(records[0].metadata["consecutiveFailures"], "0")
        XCTAssertEqual(records[0].metadata["timeSinceLastSuccess"], "unavailable")
        XCTAssertEqual(records[1].metadata["lastMessageID"], cursor.lastMessageID?.uuidString.uppercased())
        XCTAssertEqual(records[1].metadata["consecutiveFailures"], "0")
        XCTAssertEqual(records[1].metadata["timeSinceLastSuccess"], "0.0")
        XCTAssertEqual(records[2].metadata["consecutiveFailures"], "0")
        XCTAssertEqual(records[2].metadata["timeSinceLastSuccess"], "0.0")
    }

    func testFailureIncrementsCountersAndResetsAfterSuccess() async throws {
        let recorder = LogRecorder()
        let logger = Logger(label: "HistorySyncStateClient") { _ in
            TestLogHandler(recorder: recorder)
        }
        let fileManager = FlakyFileManager()
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_500)
        let client = HistorySyncStateClient(
            fileManager: fileManager,
            configuration: HistorySyncStateClient.Configuration(baseDirectory: temporaryDirectory),
            logger: logger,
            dateProvider: { fixedDate }
        )

        let conversationID = UUID()
        _ = await client.loadCursor(for: conversationID)
        let cursor = HistorySyncCursor(lastUpdatedAt: fixedDate, lastMessageID: nil)

        do {
            try await client.saveCursor(cursor, for: conversationID)
            XCTFail("Expected failure")
        } catch {
            // Expected
        }

        try await client.saveCursor(cursor, for: conversationID)

        let messages = recorder.snapshot().map(\.message)
        XCTAssertEqual(messages, ["sync_start", "sync_failure", "cursor_advanced", "sync_success"])

        let records = recorder.snapshot()
        XCTAssertEqual(records[1].metadata["consecutiveFailures"], "1")
        XCTAssertEqual(records[1].metadata["timeSinceLastSuccess"], "unavailable")
        XCTAssertEqual(records[1].metadata["lastMessageID"], historySyncStateNullUUID)
        XCTAssertEqual(records[2].metadata["consecutiveFailures"], "0")
        XCTAssertEqual(records[2].metadata["timeSinceLastSuccess"], "0.0")
        XCTAssertEqual(records[3].metadata["consecutiveFailures"], "0")
        XCTAssertEqual(records[3].metadata["timeSinceLastSuccess"], "0.0")
    }
}

private let historySyncStateNullUUID = "00000000-0000-0000-0000-000000000000"
private let historySyncStateEpoch = Date(timeIntervalSince1970: 0)

private struct LogRecord {
    var level: Logger.Level
    var message: String
    var metadata: [String: String]
}

private final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [LogRecord] = []

    func append(_ record: LogRecord) {
        lock.lock()
        records.append(record)
        lock.unlock()
    }

    func snapshot() -> [LogRecord] {
        lock.lock()
        let value = records
        lock.unlock()
        return value
    }
}

private struct TestLogHandler: LogHandler {
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace

    private let recorder: LogRecorder

    init(recorder: LogRecorder) {
        self.recorder = recorder
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        var combined = self.metadata
        if let metadata {
            combined.merge(metadata) { _, new in new }
        }

        let record = LogRecord(
            level: level,
            message: String(describing: message),
            metadata: combined.mapValues { value in
                switch value {
                case let .string(str):
                    return str
                default:
                    return String(describing: value)
                }
            }
        )
        recorder.append(record)
    }
}

private final class FlakyFileManager: FileManager {
    private let underlying = FileManager.default
    private var shouldFail = true

    override func fileExists(atPath path: String) -> Bool {
        underlying.fileExists(atPath: path)
    }

    override func createDirectory(
        at url: URL,
        withIntermediateDirectories createIntermediates: Bool,
        attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        if shouldFail {
            shouldFail = false
            throw NSError(domain: "FlakyFileManager", code: 1)
        }
        try underlying.createDirectory(
            at: url,
            withIntermediateDirectories: createIntermediates,
            attributes: attributes
        )
    }

    override func removeItem(at URL: URL) throws {
        try underlying.removeItem(at: URL)
    }

    override func url(
        for directory: FileManager.SearchPathDirectory,
        in domain: FileManager.SearchPathDomainMask,
        appropriateFor url: URL?,
        create shouldCreate: Bool
    ) throws -> URL {
        try underlying.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
    }
}
