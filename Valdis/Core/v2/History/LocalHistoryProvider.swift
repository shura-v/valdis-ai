import Foundation

actor LocalHistoryProvider: HistoryProvider {
    private let storageClient: StorageClient

    init(storageClient: StorageClient) {
        self.storageClient = storageClient
    }

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        _ = cursor
        try Task.checkCancellation()
        _ = storageClient
        return []
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
