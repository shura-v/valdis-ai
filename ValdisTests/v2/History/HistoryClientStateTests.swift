import Dependencies
import Logging
import XCTest
@testable import Valdis

final class HistoryClientStateTests: XCTestCase {
    private var storage: Storage!
    private var historyStateRepo: HistoryStateRepo!
    private var historySyncStateClient: HistorySyncStateClient!
    private let logger = Logger(label: "HistoryClientStateTests")

    override func setUpWithError() throws {
        try super.setUpWithError()
        storage = try Storage.makeInMemoryTestStorage()
        historyStateRepo = storage.historyState
        historySyncStateClient = HistorySyncStateClient(historyStateRepo: historyStateRepo, logger: logger)
    }

    override func tearDownWithError() throws {
        historySyncStateClient = nil
        historyStateRepo = nil
        storage = nil
        try super.tearDownWithError()
    }

    func testStateReflectsPersistedInitialSyncFlag() async throws {
        let conversationID = UUID()
        let stubSessions = CapabilitySessionsClient(
            current: { _ in nil },
            observe: { _ in AsyncStream { continuation in continuation.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let makeHistoryClient: () -> HistoryClient = {
            withDependencies {
                $0.historySyncStateClient = self.historySyncStateClient
                $0.capabilitySessions = stubSessions
                $0.messages = .testValue
                $0.chatRealtime = .testValue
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
