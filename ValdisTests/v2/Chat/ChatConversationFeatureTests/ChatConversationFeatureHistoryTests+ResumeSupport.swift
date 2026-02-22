import ComposableArchitecture
import XCTest

@testable import Valdis

struct HistoryResumeSyncStateClientStub: HistorySyncStateClientType {
    var cursor: HistorySyncCursor = HistorySyncCursor()

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return cursor
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        _ = cursor
        _ = conversationID
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {}

    func hasCompletedInitialSync(for conversationID: UUID) async -> Bool {
        _ = conversationID
        return false
    }

    func markInitialSyncCompleted(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func clearInitialSyncState(for conversationID: UUID) async throws {
        _ = conversationID
    }
}
