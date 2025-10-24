import Foundation

protocol HistoryProvider: Sendable {
    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent]
    func events() async -> AsyncStream<HistorySyncEvent>
}

enum HistoryProviderConfiguration {
    static let eventBufferLimit: Int = 64
}
