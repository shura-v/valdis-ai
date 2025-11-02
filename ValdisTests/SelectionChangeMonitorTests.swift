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

    func testCapabilityEventsTriggerResetWhenPipelineEnabled() async {
        let historyClient = SpyHistorySyncStateClient()
        let dispatcher = SpyChatRootDispatcher()
        let monitor = SelectionChangeMonitor()
        let settingsStore = makeSettingsStore()
        monitor.configure(
            historyClient: historyClient,
            dispatcher: dispatcher,
            appSettingsStore: settingsStore
        )

        let selection = RoleSelectionSnapshot<LLMParams>(
            instanceId: UUID(),
            resourceID: "model",
            params: nil,
            updatedAt: .now
        )
        monitor.update(llm: selection, authority: .remote)
        await monitor.drain()

        let sessionRegistry = CapabilitySessionStateRegistry()
        let factory = LlmCapabilityFactory { _ in StubCapability() }
        let policy = SessionPolicy()
        let capabilitySessions = CapabilitySessionRegistry(
            sessionRegistry: sessionRegistry,
            llmFactory: factory,
            sttFactory: .unsupported,
            ttsFactory: .unsupported,
            historyFactory: HistoryCapabilityFactory { descriptor in
                HistorySession(descriptor: descriptor, mode: .noop)
            },
            policy: policy
        )
        let legacySessionsClient = CapabilitySessionRegistryClient.live(registry: capabilitySessions)
        let sessionsClient = CapabilitySessionsClient.live(
            registry: capabilitySessions,
            stateRegistry: sessionRegistry
        )
        let pipelineFlag = LockedValue(true)

        if let current = await sessionsClient.current(.llm) {
            await monitor.applyInitialSessionState(current, using: sessionsClient)
        }
        monitor.observeSessionStates(
            using: sessionsClient,
            isEnabled: { pipelineFlag.get() }
        )

        await Task.yield()

        let descriptor = ProviderDescriptor(
            id: selection.instanceId,
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let snapshot = ProviderSnapshot(
            id: descriptor.id,
            capability: .llm,
            kind: descriptor.kind,
            label: descriptor.kind.label,
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        do {
            try await legacySessionsClient.updateSelection(
                CapabilitySessionSelection(llm: snapshot)
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await monitor.drain()

        do {
            try await legacySessionsClient.updateSelection(
                CapabilitySessionSelection(llm: nil)
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        await monitor.drain()

        let resetCallCount = await historyClient.resetCallCount
        XCTAssertEqual(resetCallCount, 1)
        XCTAssertEqual(dispatcher.recordedActions.count, 2)
        let tailActions = Array(dispatcher.recordedActions.suffix(2))
        XCTAssertEqual(tailActions.first, .list(.reload))
        XCTAssertEqual(
            tailActions.last,
            .conversation(.requestHistory(shouldFlush: false))
        )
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

private struct StubCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        _ = request
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

@MainActor
private final class SpyChatRootDispatcher: ChatRootActionDispatching {
    private(set) var recordedActions: [ChatRootFeature.Action] = []

    func send(_ action: ChatRootFeature.Action) {
        recordedActions.append(action)
    }
}
