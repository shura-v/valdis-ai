import Foundation

actor LocalHistoryProvider: HistoryProvider {
    private let workflowStorage: WorkflowStorageClient

    init(workflowStorage: WorkflowStorageClient) {
        self.workflowStorage = workflowStorage
    }

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        _ = cursor
        try Task.checkCancellation()
        _ = workflowStorage
        return []
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
