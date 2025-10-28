import Dependencies
import Foundation
import Logging

protocol HistorySyncStateClientType: Sendable {
    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor
    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws
    func removeCursor(for conversationID: UUID) async throws
    func resetState() async throws
}

actor HistorySyncStateClient: HistorySyncStateClientType {
    static let schemaVersion: Int = 1
    private static let uuidNullString = "00000000-0000-0000-0000-000000000000"
    private static let timestampFormat = Date.ISO8601FormatStyle(
        timeZone: TimeZone(secondsFromGMT: 0)!,
        includingFractionalSeconds: true
    )
    private static let legacyTimestampFormat = Date.ISO8601FormatStyle(
        timeZone: TimeZone(secondsFromGMT: 0)!,
        includingFractionalSeconds: false
    )
    private static let minimumCursorDate = Date(timeIntervalSince1970: 0)

    struct Configuration: Sendable {
        var baseDirectory: URL?

        init(baseDirectory: URL? = nil) {
            self.baseDirectory = baseDirectory
        }
    }

    enum HistorySyncStateClientError: Error, Sendable {
        case failedToEnsureDirectory(message: String)
        case failedToWriteState(message: String)
        case failedToResetState(message: String)
    }

    private struct FilePayload: Codable, Equatable, Sendable {
        var version: Int
        var sync: SyncSection

        init(version: Int = HistorySyncStateClient.schemaVersion, sync: SyncSection = SyncSection()) {
            self.version = version
            self.sync = sync
        }

        struct SyncSection: Codable, Equatable, Sendable {
            var conversations: [String: ConversationEntry]

            init(conversations: [String: ConversationEntry] = [:]) {
                self.conversations = conversations
            }
        }
    }

    private let fileManager: FileManager
    private let directoryURL: URL
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let logger: Logger
    private let dateProvider: @Sendable () -> Date
    private var cachedState: FilePayload?
    private var consecutiveFailures: Int = 0
    private var lastSuccessAt: Date?

    init(
        fileManager: FileManager = .default,
        configuration: Configuration = Configuration(),
        logger: Logger = Logger(label: "HistorySyncStateClient"),
        dateProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileManager = fileManager
        self.logger = logger
        self.dateProvider = dateProvider

        let resolvedBase: URL
        if let baseDirectory = configuration.baseDirectory {
            resolvedBase = baseDirectory
        } else if let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) {
            resolvedBase = appSupport
        } else {
            resolvedBase = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        }

        self.directoryURL = resolvedBase.appendingPathComponent("sync", isDirectory: true)
        self.fileURL = directoryURL.appendingPathComponent("state.json", isDirectory: false)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom(Self.encodeDate)
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(Self.decodeDate)
        self.decoder = decoder
    }

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        let state = loadState()
        let key = self.key(for: conversationID)
        guard let entry = state.sync.conversations[key] else {
            let cursor = HistorySyncCursor()
            logSyncStart(cursor: cursor, conversationID: conversationID)
            return cursor
        }
        let cursor = Self.normalizedCursor(entry.toCursor())
        logSyncStart(cursor: cursor, conversationID: conversationID)
        return cursor
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        let normalizedCursor = Self.normalizedCursor(cursor)
        var state = loadState()
        state.version = Self.schemaVersion
        state.sync.conversations[self.key(for: conversationID)] = ConversationEntry(cursor: normalizedCursor)
        do {
            try persist(state: state)
            registerSuccess(cursor: normalizedCursor, conversationID: conversationID)
        } catch {
            registerFailure(cursor: normalizedCursor, conversationID: conversationID, error: error)
            throw error
        }
    }

    func removeCursor(for conversationID: UUID) async throws {
        var state = loadState()
        state.version = Self.schemaVersion
        state.sync.conversations.removeValue(forKey: self.key(for: conversationID))
        try persist(state: state)
    }

    func resetState() async throws {
        cachedState = nil

        guard fileManager.fileExists(atPath: fileURL.path) else {
            return
        }

        do {
            try fileManager.removeItem(at: fileURL)
        } catch {
            logger.error(
                "sync_failure",
                metadata: [
                    "error": .string(String(describing: error)),
                    "reason": .string("reset"),
                    "consecutiveFailures": .stringConvertible(consecutiveFailures),
                    "timeSinceLastSuccess": formattedTimeSinceLastSuccess(at: dateProvider())
                ]
            )
            throw HistorySyncStateClientError.failedToResetState(message: String(describing: error))
        }
    }

    private func loadState() -> FilePayload {
        if let cachedState {
            return cachedState
        }

        guard fileManager.fileExists(atPath: fileURL.path) else {
            let initial = FilePayload()
            cachedState = initial
            return initial
        }

        do {
            let data = try Data(contentsOf: fileURL)
            var decoded = try decoder.decode(FilePayload.self, from: data)
            if decoded.version != Self.schemaVersion {
                logger.notice(
                    "Resetting history sync state due to schema mismatch",
                    metadata: [
                        "foundVersion": .stringConvertible(decoded.version),
                        "expectedVersion": .stringConvertible(Self.schemaVersion)
                    ]
                )
                try? fileManager.removeItem(at: fileURL)
                decoded = FilePayload()
            }
            cachedState = decoded
            return decoded
        } catch {
            logger.error(
                "sync_failure",
                metadata: ["error": .string(String(describing: error))]
            )
            let timestamp = Int(Date().timeIntervalSince1970)
            let backupURL = directoryURL.appendingPathComponent(
                "state.\(timestamp).corrupted.json",
                isDirectory: false
            )
            do {
                if fileManager.fileExists(atPath: fileURL.path) {
                    _ = try? fileManager.removeItem(at: backupURL)
                    try fileManager.moveItem(at: fileURL, to: backupURL)
                }
            } catch let moveError {
                logger.warning(
                    "Failed to quarantine corrupted state; removing original",
                    metadata: ["error": .string(String(describing: moveError))]
                )
                _ = try? fileManager.removeItem(at: fileURL)
            }
            let fallback = FilePayload()
            cachedState = fallback
            return fallback
        }
    }

    private func persist(state: FilePayload) throws {
        do {
            try ensureDirectoryExists()
        } catch {
            throw HistorySyncStateClientError.failedToEnsureDirectory(message: String(describing: error))
        }

        do {
            let data = try encoder.encode(state)
            try data.write(to: fileURL, options: [.atomic])
            cachedState = state
        } catch {
            throw HistorySyncStateClientError.failedToWriteState(message: String(describing: error))
        }
    }

    private func ensureDirectoryExists() throws {
        if fileManager.fileExists(atPath: directoryURL.path) {
            return
        }
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: nil)
    }

    private func key(for conversationID: UUID) -> String {
        conversationID.uuidString.lowercased()
    }

    private static func encodeDate(_ date: Date, encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let formatted = date.formatted(Self.timestampFormat)
        try container.encode(formatted)
    }

    private static func decodeDate(_ decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        return try Date(value, strategy: Self.timestampFormat)
    }

    private func logSyncStart(cursor: HistorySyncCursor, conversationID: UUID) {
        let now = dateProvider()
        let normalizedCursor = Self.normalizedCursor(cursor)
        var metadata = metadata(for: conversationID, cursor: normalizedCursor)
        metadata.merge(counterMetadata(at: now)) { _, new in new }
        logger.info("sync_start", metadata: metadata)
    }

    private func registerSuccess(cursor: HistorySyncCursor, conversationID: UUID) {
        let now = dateProvider()
        consecutiveFailures = 0
        lastSuccessAt = now
        let metadata = mergedMetadata(for: conversationID, cursor: cursor, at: now)
        logger.info("cursor_advanced", metadata: metadata)
        logger.info("sync_success", metadata: metadata)
    }

    private func registerFailure(cursor: HistorySyncCursor, conversationID: UUID, error: Error) {
        consecutiveFailures += 1
        let now = dateProvider()
        var metadata = mergedMetadata(for: conversationID, cursor: cursor, at: now)
        metadata["error"] = .string(String(describing: error))
        logger.error("sync_failure", metadata: metadata)
    }

    private func metadata(for conversationID: UUID, cursor: HistorySyncCursor) -> Logger.Metadata {
        [
            "conversationID": .string(conversationID.uuidString.lowercased()),
            "lastSyncTimestamp": .string(cursor.lastUpdatedAt.formatted(Self.timestampFormat)),
            "lastMessageID": .string(cursor.lastMessageID?.uuidString.uppercased() ?? Self.uuidNullString)
        ]
    }

    private func counterMetadata(at currentDate: Date) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "consecutiveFailures": .stringConvertible(consecutiveFailures)
        ]
        metadata["timeSinceLastSuccess"] = formattedTimeSinceLastSuccess(at: currentDate)
        return metadata
    }

    private func formattedTimeSinceLastSuccess(at currentDate: Date) -> Logger.Metadata.Value {
        guard let lastSuccessAt else {
            return .string("unavailable")
        }
        let interval = currentDate.timeIntervalSince(lastSuccessAt)
        return .stringConvertible(interval)
    }

    private func mergedMetadata(
        for conversationID: UUID,
        cursor: HistorySyncCursor,
        at currentDate: Date
    ) -> Logger.Metadata {
        var metadata = metadata(for: conversationID, cursor: cursor)
        metadata.merge(counterMetadata(at: currentDate)) { _, new in new }
        return metadata
    }

    private static func normalizedCursor(_ cursor: HistorySyncCursor) -> HistorySyncCursor {
        let normalizedDate = max(cursor.lastUpdatedAt, minimumCursorDate)
        return HistorySyncCursor(lastUpdatedAt: normalizedDate, lastMessageID: cursor.lastMessageID)
    }

    private struct ConversationEntry: Codable, Equatable, Sendable {
        private enum CodingKeys: String, CodingKey {
            case lastSyncTimestamp
            case lastMessageID
        }

        var lastSyncTimestamp: Date
        var lastMessageID: UUID?

        init(lastSyncTimestamp: Date, lastMessageID: UUID?) {
            self.lastSyncTimestamp = lastSyncTimestamp
            self.lastMessageID = lastMessageID
        }

        init(cursor: HistorySyncCursor) {
            let normalized = HistorySyncStateClient.normalizedCursor(cursor)
            self.init(lastSyncTimestamp: normalized.lastUpdatedAt, lastMessageID: normalized.lastMessageID)
        }

        func toCursor() -> HistorySyncCursor {
            HistorySyncCursor(lastUpdatedAt: lastSyncTimestamp, lastMessageID: lastMessageID)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let timestamp = try container.decode(String.self, forKey: .lastSyncTimestamp)
            let messageIdentifier = try container.decodeIfPresent(String.self, forKey: .lastMessageID)

            if let parsedDate = try? Date(timestamp, strategy: HistorySyncStateClient.timestampFormat) {
                self.lastSyncTimestamp = parsedDate
            } else if let parsedDate = try? Date(timestamp, strategy: HistorySyncStateClient.legacyTimestampFormat) {
                self.lastSyncTimestamp = parsedDate
            } else {
                throw DecodingError.dataCorruptedError(
                    forKey: .lastSyncTimestamp,
                    in: container,
                    debugDescription: "Invalid ISO8601 timestamp"
                )
            }

            if let messageIdentifier {
                let normalizedIdentifier = messageIdentifier.uppercased()
                if normalizedIdentifier == HistorySyncStateClient.uuidNullString {
                    self.lastMessageID = nil
                } else if let uuid = UUID(uuidString: normalizedIdentifier) {
                    self.lastMessageID = uuid
                } else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .lastMessageID,
                        in: container,
                        debugDescription: "Invalid UUID string"
                    )
                }
            } else {
                self.lastMessageID = nil
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(lastSyncTimestamp.formatted(HistorySyncStateClient.timestampFormat), forKey: .lastSyncTimestamp)
            let identifier = lastMessageID?.uuidString.uppercased() ?? HistorySyncStateClient.uuidNullString
            try container.encode(identifier, forKey: .lastMessageID)
        }
    }
}

private enum HistorySyncStateClientKey: DependencyKey {
    static let liveValue: any HistorySyncStateClientType = HistorySyncStateClient()
    static let testValue: any HistorySyncStateClientType = HistorySyncStateClient(
        fileManager: .default,
        configuration: HistorySyncStateClient.Configuration(
            baseDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("HistorySyncStateClientTests", isDirectory: true)
        )
    )
    static let previewValue: any HistorySyncStateClientType = HistorySyncStateClient()
}

extension DependencyValues {
    var historySyncStateClient: any HistorySyncStateClientType {
        get { self[HistorySyncStateClientKey.self] }
        set { self[HistorySyncStateClientKey.self] = newValue }
    }
}
