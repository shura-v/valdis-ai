import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class SelectionChangeMonitorTests: XCTestCase {
    func testLLMProviderChangeTriggersResetAndReload() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore()
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        monitor.update(llm: nil, authority: nil)

        let newSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )

        monitor.update(llm: newSelection, authority: .remote)
        await monitor.drain()

        let resetCallCountAfterFirstUpdate = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCountAfterFirstUpdate, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
        XCTAssertEqual(dispatcher.recordedActions[0], .list(.reload))
        XCTAssertEqual(
            dispatcher.recordedActions[1],
            .conversation(.requestHistory(shouldFlush: false))
        )

        monitor.update(llm: newSelection, authority: .remote)
        await monitor.drain()

        let resetCallCountAfterSecondUpdate = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCountAfterSecondUpdate, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
    }

    func testAuthorityEscalationTriggersReset() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore()
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )

        monitor.update(llm: llmSelection, authority: .local)

        monitor.update(llm: llmSelection, authority: .remote)
        await monitor.drain()

        let resetCallCountAfterHistoryChange = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCountAfterHistoryChange, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
    }

    func testServerBackedConnectionOpenedTriggersSyncWithoutReset() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore()
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        monitor.update(llm: llmSelection, authority: .remote)
        monitor.handleServerBackedConnectionOpened()
        await monitor.drain()

        let resetCallCount = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCount, 0)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
        XCTAssertEqual(dispatcher.recordedActions[0], .list(.reload))
        XCTAssertEqual(
            dispatcher.recordedActions[1],
            .conversation(.requestHistory(shouldFlush: false))
        )
    }

    func testServerBackedConnectionOpenedIgnoredWhenHistoryLocal() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore()
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        monitor.update(llm: llmSelection, authority: .local)
        monitor.handleServerBackedConnectionOpened()
        await monitor.drain()

        let resetCallCount = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCount, 0)
        XCTAssertEqual(dispatcher.recordedActions.count, 0)
    }

    func testAppActivationTriggersSyncAfterInitialServerSelection() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore()
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        monitor.update(llm: llmSelection, authority: .remote)
        monitor.handleAppActivation()
        await monitor.drain()

        let resetCallCount = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCount, 0)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
        XCTAssertEqual(dispatcher.recordedActions[0], .list(.reload))
        XCTAssertEqual(
            dispatcher.recordedActions[1],
            .conversation(.requestHistory(shouldFlush: false))
        )
    }

    func testLocalServerEnabledSkipsServerBackedSync() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore(isLocalServerEnabled: true)
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        monitor.update(llm: llmSelection, authority: .remote)
        monitor.handleServerBackedConnectionOpened()
        await monitor.drain()

        let resetCallCount = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCount, 0)
        XCTAssertEqual(dispatcher.recordedActions.count, 0)
    }
}

@MainActor
private func makeSettingsStore(
    isLocalServerEnabled: Bool = false
) -> StoreOf<AppSettingsFeature> {
    Store(initialState: AppSettingsFeature.State(isLocalRealtimeServerEnabled: isLocalServerEnabled)) {
        AppSettingsFeature()
    }
}

private actor SpyHistorySyncStateClient: HistorySyncStateClientType {
    private(set) var resetCallCount: Int = 0

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return HistorySyncCursor()
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        _ = (cursor, conversationID)
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {
        resetCallCount += 1
    }
}

@MainActor
private final class SpyChatRootDispatcher: ChatRootActionDispatching {
    private(set) var recordedActions: [ChatRootFeature.Action] = []

    func send(_ action: ChatRootFeature.Action) {
        recordedActions.append(action)
    }
}
