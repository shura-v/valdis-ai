import XCTest
@testable import Valdis

@MainActor
final class SelectionChangeMonitorTests: XCTestCase {
    func testLLMProviderChangeTriggersResetAndReload() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        monitor.configure(historyClient: historyClient, dispatcher: dispatcher)

        monitor.update(llm: nil, provider: nil)

        let newSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )

        let serverProvider = makeProvider(connectionType: .serverBacked)

        monitor.update(llm: newSelection, provider: serverProvider)
        await monitor.drain()

        let resetCallCountAfterFirstUpdate = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCountAfterFirstUpdate, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
        XCTAssertEqual(dispatcher.recordedActions[0], .list(.reload))
        XCTAssertEqual(
            dispatcher.recordedActions[1],
            .conversation(.requestHistory(shouldFlush: false))
        )

        monitor.update(llm: newSelection, provider: serverProvider)
        await monitor.drain()

        let resetCallCountAfterSecondUpdate = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCountAfterSecondUpdate, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
    }

    func testAuthorityEscalationTriggersReset() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        monitor.configure(historyClient: historyClient, dispatcher: dispatcher)

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )

        let localProvider = makeProvider(connectionType: .http)
        monitor.update(llm: llmSelection, provider: localProvider)

        let serverProvider = makeProvider(connectionType: .serverBacked)
        monitor.update(llm: llmSelection, provider: serverProvider)
        await monitor.drain()

        let resetCallCountAfterHistoryChange = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCountAfterHistoryChange, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
    }

    func testServerBackedConnectionOpenedTriggersSyncWithoutReset() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        monitor.configure(historyClient: historyClient, dispatcher: dispatcher)

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        let serverProvider = makeProvider(connectionType: .serverBacked)

        monitor.update(llm: llmSelection, provider: serverProvider)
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
        monitor.configure(historyClient: historyClient, dispatcher: dispatcher)

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        let localProvider = makeProvider(connectionType: .http)

        monitor.update(llm: llmSelection, provider: localProvider)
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
        monitor.configure(historyClient: historyClient, dispatcher: dispatcher)

        let llmSelection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        let serverProvider = makeProvider(connectionType: .serverBacked)

        monitor.update(llm: llmSelection, provider: serverProvider)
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
}

private extension SelectionChangeMonitorTests {
    func makeProvider(connectionType: ConnectionType) -> ProviderInstance {
        let provider = ProviderInstance()
        provider.id = UUID()
        switch connectionType {
        case .serverBacked:
            provider.providerKind = .serverBacked
        case .http:
            provider.providerKind = .ollama
        case .onDevice:
            provider.providerKind = .apple
        }
        return provider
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
