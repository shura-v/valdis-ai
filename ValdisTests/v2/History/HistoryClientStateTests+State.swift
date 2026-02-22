import Dependencies
import Logging
import XCTest
@testable import Valdis

extension HistoryClientStateTests {
    func testStateReflectsPersistedInitialSyncFlag() async throws {
        let conversationID = UUID()
        let stubSessions = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
            observeHistory: { _ in AsyncStream { continuation in continuation.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )

        let makeHistoryClient: () -> HistoryClient = {
            withDependencies {
                $0.historySyncStateClient = self.historySyncStateClient
                $0.capabilitySessions = stubSessions
                $0.messages = .testValue
                $0.storageClient = .unimplemented
            } operation: {
                HistoryClient.live(logger: self.logger)
            }
        }

        let initialClient = makeHistoryClient()
        let initialState = await initialClient.state(conversationID)
        XCTAssertFalse(initialState.hasCompletedInitialSync)

        try await historySyncStateClient.markInitialSyncCompleted(for: conversationID)

        let rehydratedClient = makeHistoryClient()
        let rehydratedState = await rehydratedClient.state(conversationID)
        XCTAssertTrue(rehydratedState.hasCompletedInitialSync)
    }

}
