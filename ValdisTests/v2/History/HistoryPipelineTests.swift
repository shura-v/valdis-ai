import ComposableArchitecture
import Foundation
import Logging
import XCTest
@testable import Valdis

final class HistoryPipelineTests: XCTestCase {
    @MainActor
    func testSyncRequestsFollowStateTransitions() async throws {
        let harness = HistoryPipelineTestHarness()
        let syncState = HistorySyncStateClientSpy()
        let appSettingsStore = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        }

        let client = withDependencies {
            $0.capabilitySessions = harness.makeClient()
            $0.historySyncStateClient = syncState
            $0.appSettings = .live(store: appSettingsStore)
        } operation: {
            HistoryPipelineClient.live(logger: Logger(label: "HistoryPipelineTests.Sync"))
        }

        let events = client.events()
        var iterator = events.makeAsyncIterator()

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://history.example.com"
        )
        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connecting,
                failure: nil
            )
        )

        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
        )

        guard let initialConnected = await iterator.next() else {
            XCTFail("Expected connected sync event")
            return
        }
        XCTAssertEqual(initialConnected, .syncRequested(resetState: false))
        let resetsAfterConnected = await syncState.resetCount()
        XCTAssertEqual(resetsAfterConnected, 0)

        harness.send(
            SessionState(
                capability: .llm,
                provider: nil,
                phase: .disconnecting,
                failure: nil
            )
        )

        guard let removalEvent = await iterator.next() else {
            XCTFail("Expected removal-triggered sync event")
            return
        }
        XCTAssertEqual(removalEvent, .syncRequested(resetState: true))
        let resetsAfterRemoval = await syncState.resetCount()
        XCTAssertEqual(resetsAfterRemoval, 1)
        
        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connecting,
                failure: nil
            )
        )

        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
        )

        guard let reconnectEvent = await iterator.next() else {
            XCTFail("Expected reconnect sync event")
            return
        }
        XCTAssertEqual(reconnectEvent, .syncRequested(resetState: false))
        let resetsAfterReconnect = await syncState.resetCount()
        XCTAssertEqual(resetsAfterReconnect, 1)

        harness.finish()
    }

    @MainActor
    func testExplicitResetForcesHistoryReset() async throws {
        let harness = HistoryPipelineTestHarness()
        let syncState = HistorySyncStateClientSpy()
        let appSettingsStore = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        }

        let client = withDependencies {
            $0.capabilitySessions = harness.makeClient()
            $0.historySyncStateClient = syncState
            $0.appSettings = .live(store: appSettingsStore)
        } operation: {
            HistoryPipelineClient.live(logger: Logger(label: "HistoryPipelineTests.Reset"))
        }

        let events = client.events()
        var iterator = events.makeAsyncIterator()

        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History",
            baseURL: "wss://history-reset.example.com"
        )

        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connecting,
                failure: nil
            )
        )

        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
        )

        _ = await iterator.next() // initial connected sync

        harness.send(
            SessionState(
                capability: .llm,
                provider: provider,
                phase: .disconnecting,
                failure: SessionFailure(
                    reason: .explicitReset,
                    message: nil,
                    occurredAt: .now
                )
            )
        )

        guard let resetEvent = await iterator.next() else {
            XCTFail("Expected reset event after explicit reset")
            return
        }
        XCTAssertEqual(resetEvent, .syncRequested(resetState: true))
        let resetsAfter = await syncState.resetCount()
        XCTAssertEqual(resetsAfter, 1)

        harness.finish()
    }

    @MainActor
    func testSkipsSyncsWhileLocalModeIsEnabledThenResumes() async throws {
        let harness = HistoryPipelineTestHarness()
        let syncState = HistorySyncStateClientSpy()
        let appSettingsStore = Store(
            initialState: AppSettingsFeature.State(isLocalRealtimeServerEnabled: true)
        ) {
            AppSettingsFeature()
        }

        let client = withDependencies {
            $0.capabilitySessions = harness.makeClient()
            $0.historySyncStateClient = syncState
            $0.appSettings = .live(store: appSettingsStore)
        } operation: {
            HistoryPipelineClient.live(logger: Logger(label: "HistoryPipelineTests.Mode"))
        }

        let events = client.events()
        var iterator = events.makeAsyncIterator()

        let providerA = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History A",
            baseURL: "wss://history-a.example.com"
        )
        let providerB = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "History B",
            baseURL: "wss://history-b.example.com"
        )
        harness.send(
            SessionState(
                capability: .llm,
                provider: providerA,
                phase: .connecting,
                failure: nil
            )
        )

        harness.send(
            SessionState(
                capability: .llm,
                provider: providerA,
                phase: .connected,
                failure: nil
            )
        )

        try? await Task.sleep(for: .milliseconds(50))
        let resetsBeforeModeToggle = await syncState.resetCount()
        XCTAssertEqual(resetsBeforeModeToggle, 0)

        appSettingsStore.send(.setLocalRealtimeServerEnabled(false))

        harness.send(
            SessionState(
                capability: .llm,
                provider: providerB,
                phase: .connecting,
                failure: nil
            )
        )

        guard let resumeReset = await iterator.next() else {
            XCTFail("Expected reset after disabling local mode")
            return
        }
        XCTAssertEqual(resumeReset, .syncRequested(resetState: true))
        let resetsAfterResume = await syncState.resetCount()
        XCTAssertEqual(resetsAfterResume, 1)

        harness.send(
            SessionState(
                capability: .llm,
                provider: providerB,
                phase: .connected,
                failure: nil
            )
        )

        guard let connectedEvent = await iterator.next() else {
            XCTFail("Expected connected sync event after disabling local mode")
            return
        }
        XCTAssertEqual(connectedEvent, .syncRequested(resetState: false))
        let resetsAfterConnected = await syncState.resetCount()
        XCTAssertEqual(resetsAfterConnected, 1)

        harness.finish()
    }
}

// MARK: - Helpers

private final class HistoryPipelineTestHarness: @unchecked Sendable {
    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let stateStream: AsyncStream<SessionState>

    init() {
        let pair = AsyncStream.makeStream(of: SessionState.self)
        self.stateStream = pair.stream
        self.stateContinuation = pair.continuation
    }

    func makeClient() -> CapabilitySessionsClient {
        CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { capability, _ in
                guard capability == .llm else {
                    return AsyncStream { $0.finish() }
                }
                return self.stateStream
            },
            observeHistory: { _ in self.stateStream },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )
    }

    func send(_ state: SessionState) {
        stateContinuation.yield(state)
    }

    func finish() {
        stateContinuation.finish()
    }
}

private actor HistorySyncStateClientSpy: HistorySyncStateClientType {
    private var resetInvocations = 0

    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        HistorySyncCursor()
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {}

    func removeCursor(for conversationID: UUID) async throws {}

    func resetState() async throws {
        resetInvocations += 1
    }

    func hasCompletedInitialSync(for conversationID: UUID) async -> Bool { false }

    func markInitialSyncCompleted(for conversationID: UUID) async throws {}

    func clearInitialSyncState(for conversationID: UUID) async throws {}

    func resetCount() async -> Int {
        resetInvocations
    }
}
