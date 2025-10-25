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

    private struct ConversationEntry: Codable, Equatable, Sendable {
        var lastSyncTimestamp: Date
        var lastMessageID: UUID?

        init(lastSyncTimestamp: Date, lastMessageID: UUID?) {
            self.lastSyncTimestamp = lastSyncTimestamp
            self.lastMessageID = lastMessageID
        }

        init(cursor: HistorySyncCursor) {
            self.init(lastSyncTimestamp: cursor.lastUpdatedAt, lastMessageID: cursor.lastMessageID)
        }

        func toCursor() -> HistorySyncCursor {
            HistorySyncCursor(lastUpdatedAt: lastSyncTimestamp, lastMessageID: lastMessageID)
        }
    }

    private let fileManager: FileManager
    private let directoryURL: URL
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let logger = Logger(label: "HistorySyncStateClient")
    private var cachedState: FilePayload?

    init(fileManager: FileManager = .default, configuration: Configuration = Configuration()) {
        self.fileManager = fileManager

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
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        let state = loadState()
        let key = self.key(for: conversationID)
        guard let entry = state.sync.conversations[key] else {
            return HistorySyncCursor()
        }
        return entry.toCursor()
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        var state = loadState()
        state.version = Self.schemaVersion
        state.sync.conversations[self.key(for: conversationID)] = ConversationEntry(cursor: cursor)
        try persist(state: state)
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
                "Failed to reset history sync state",
                metadata: ["error": .string(String(describing: error))]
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
            let decoded = try decoder.decode(FilePayload.self, from: data)
            cachedState = decoded
            return decoded
        } catch {
            logger.error(
                "Failed to decode history sync state",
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
            logger.error(
                "Failed to create sync directory",
                metadata: ["error": .string(String(describing: error))]
            )
            throw HistorySyncStateClientError.failedToEnsureDirectory(message: String(describing: error))
        }

        do {
            let data = try encoder.encode(state)
            try data.write(to: fileURL, options: [.atomic])
            cachedState = state
        } catch {
            logger.error(
                "Failed to write history sync state",
                metadata: ["error": .string(String(describing: error))]
            )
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
