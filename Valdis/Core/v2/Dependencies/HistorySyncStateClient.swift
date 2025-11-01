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
    private let historyStateRepo: HistoryStateRepo
    private let logger: Logger
    private let dateProvider: @Sendable () -> Date
    private var consecutiveFailures: Int = 0
    private var lastSuccessAt: Date?
    private let minimumCursorDate = Date(timeIntervalSince1970: 0)
    private let timestampFormat = Date.ISO8601FormatStyle(
        includingFractionalSeconds: true,
        timeZone: TimeZone(secondsFromGMT: 0)!
    )

    init(
        historyStateRepo: HistoryStateRepo,
        logger: Logger = Logger(label: "HistorySyncStateClient"),
        dateProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.historyStateRepo = historyStateRepo
        self.logger = logger
        self.dateProvider = dateProvider
    }

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        let cursor: HistorySyncCursor
        do {
            if let snapshot = try await historyStateRepo.load(conversationId: conversationID) {
                cursor = normalizedCursor(
                    HistorySyncCursor(
                        lastUpdatedAt: snapshot.lastSyncAt,
                        lastMessageID: snapshot.lastMessageId
                    )
                )
            } else {
                cursor = HistorySyncCursor()
            }
        } catch {
            logger.error(
                "sync_failure",
                metadata: [
                    "conversationID": .string(conversationID.uuidString.lowercased()),
                    "error": .string(String(describing: error)),
                    "reason": .string("load")
                ]
            )
            cursor = HistorySyncCursor()
        }

        logSyncStart(cursor: cursor, conversationID: conversationID)
        return cursor
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        let normalized = normalizedCursor(cursor)
        let snapshot = HistoryStateSnapshot(
            conversationId: conversationID,
            lastSyncAt: normalized.lastUpdatedAt,
            lastMessageId: normalized.lastMessageID
        )
        do {
            try await historyStateRepo.upsert(snapshot)
            registerSuccess(cursor: normalized, conversationID: conversationID)
        } catch {
            registerFailure(cursor: normalized, conversationID: conversationID, error: error)
            throw error
        }
    }

    func removeCursor(for conversationID: UUID) async throws {
        do {
            try await historyStateRepo.remove(conversationId: conversationID)
        } catch {
            logger.error(
                "sync_failure",
                metadata: [
                    "conversationID": .string(conversationID.uuidString.lowercased()),
                    "error": .string(String(describing: error)),
                    "reason": .string("remove")
                ]
            )
            throw error
        }
    }

    func resetState() async throws {
        do {
            try await historyStateRepo.reset()
            consecutiveFailures = 0
            lastSuccessAt = nil
        } catch {
            logger.error(
                "sync_failure",
                metadata: [
                    "error": .string(String(describing: error)),
                    "reason": .string("reset")
                ]
            )
            throw error
        }
    }
}

private extension HistorySyncStateClient {
    func normalizedCursor(_ cursor: HistorySyncCursor) -> HistorySyncCursor {
        let normalizedDate = max(cursor.lastUpdatedAt, minimumCursorDate)
        return HistorySyncCursor(
            lastUpdatedAt: normalizedDate,
            lastMessageID: cursor.lastMessageID
        )
    }

    func logSyncStart(cursor: HistorySyncCursor, conversationID: UUID) {
        let now = dateProvider()
        var metadata = metadata(for: conversationID, cursor: cursor)
        metadata.merge(counterMetadata(at: now)) { _, new in new }
        logger.info("sync_start", metadata: metadata)
    }

    func registerSuccess(cursor: HistorySyncCursor, conversationID: UUID) {
        consecutiveFailures = 0
        let now = dateProvider()
        lastSuccessAt = now
        let metadata = mergedMetadata(for: conversationID, cursor: cursor, at: now)
        logger.info("cursor_advanced", metadata: metadata)
        logger.info("sync_success", metadata: metadata)
    }

    func registerFailure(cursor: HistorySyncCursor, conversationID: UUID, error: Error) {
        consecutiveFailures += 1
        let now = dateProvider()
        var metadata = mergedMetadata(for: conversationID, cursor: cursor, at: now)
        metadata["error"] = .string(String(describing: error))
        logger.error("sync_failure", metadata: metadata)
    }

    func metadata(for conversationID: UUID, cursor: HistorySyncCursor) -> Logger.Metadata {
        [
            "conversationID": .string(conversationID.uuidString.lowercased()),
            "lastSyncTimestamp": .string(cursor.lastUpdatedAt.formatted(timestampFormat)),
            "lastMessageID": .string(cursor.lastMessageID?.uuidString.uppercased() ?? HistorySyncStateClientMetadata.nullIdentifier)
        ]
    }

    func counterMetadata(at currentDate: Date) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "consecutiveFailures": .stringConvertible(consecutiveFailures)
        ]
        metadata["timeSinceLastSuccess"] = formattedTimeSinceLastSuccess(at: currentDate)
        return metadata
    }

    func formattedTimeSinceLastSuccess(at currentDate: Date) -> Logger.Metadata.Value {
        guard let lastSuccessAt else {
            return .string("unavailable")
        }
        let interval = currentDate.timeIntervalSince(lastSuccessAt)
        return .stringConvertible(interval)
    }

    func mergedMetadata(
        for conversationID: UUID,
        cursor: HistorySyncCursor,
        at currentDate: Date
    ) -> Logger.Metadata {
        var metadata = metadata(for: conversationID, cursor: cursor)
        metadata.merge(counterMetadata(at: currentDate)) { _, new in new }
        return metadata
    }
}

private enum HistorySyncStateClientMetadata {
    static let nullIdentifier = "00000000-0000-0000-0000-000000000000"
}

private struct UnimplementedHistorySyncStateClient: HistorySyncStateClientType {
    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        preconditionFailure("historySyncStateClient dependency not configured. Missing injection for conversation: \(conversationID)")
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        preconditionFailure("historySyncStateClient dependency not configured. Missing injection for conversation: \(conversationID)")
    }

    func removeCursor(for conversationID: UUID) async throws {
        preconditionFailure("historySyncStateClient dependency not configured. Missing injection for conversation: \(conversationID)")
    }

    func resetState() async throws {
        preconditionFailure("historySyncStateClient dependency not configured.")
    }
}

private enum HistorySyncStateClientKey: DependencyKey {
    static let liveValue: any HistorySyncStateClientType = UnimplementedHistorySyncStateClient()
    static let testValue: any HistorySyncStateClientType = UnimplementedHistorySyncStateClient()
    static let previewValue: any HistorySyncStateClientType = UnimplementedHistorySyncStateClient()
}

extension DependencyValues {
    var historySyncStateClient: any HistorySyncStateClientType {
        get { self[HistorySyncStateClientKey.self] }
        set { self[HistorySyncStateClientKey.self] = newValue }
    }
}
