import ComposableArchitecture
import Foundation
import Logging
import XCTest
@testable import Valdis

final class HistoryPipelineTests: XCTestCase {
    @MainActor
    func testSyncRequestsAndBeforeDisconnectHooks() async throws {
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
        let connectionId = UUID()

        harness.send(
            SessionState(
                capability: .llm,
                connectionId: connectionId,
                provider: provider,
                phase: .connecting,
                lastTransitionAt: .now,
                failure: nil
            )
        )

        guard let firstEvent = await iterator.next() else {
            XCTFail("Expected initial sync event")
            return
        }
        XCTAssertEqual(firstEvent, .syncRequested(resetState: true))
        let resetsAfterFirst = await syncState.resetCount()
        XCTAssertEqual(resetsAfterFirst, 1)

        harness.send(
            SessionState(
                capability: .llm,
                connectionId: connectionId,
                provider: provider,
                phase: .connected,
                lastTransitionAt: .now,
                failure: nil
            )
        )

        guard let secondEvent = await iterator.next() else {
            XCTFail("Expected connected sync event")
            return
        }
        XCTAssertEqual(secondEvent, .syncRequested(resetState: false))
        let resetsAfterSecond = await syncState.resetCount()
        XCTAssertEqual(resetsAfterSecond, 1)

        let additions = harness.hookAdditions()
        XCTAssertEqual(additions, 1)

        await harness.triggerBeforeDisconnect(reason: .explicitReset)

        guard let hookEvent = await iterator.next() else {
            XCTFail("Expected before-disconnect sync event")
            return
        }
        XCTAssertEqual(hookEvent, .syncRequested(resetState: true))
        let resetsAfterHook = await syncState.resetCount()
        XCTAssertEqual(resetsAfterHook, 2)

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
        let connectionA = UUID()
        let connectionB = UUID()

        harness.send(
            SessionState(
                capability: .llm,
                connectionId: connectionA,
                provider: providerA,
                phase: .connecting,
                lastTransitionAt: .now,
                failure: nil
            )
        )

        try? await Task.sleep(for: .milliseconds(50))
        let resetsBeforeModeToggle = await syncState.resetCount()
        XCTAssertEqual(resetsBeforeModeToggle, 0)

        harness.send(
            SessionState(
                capability: .llm,
                connectionId: nil,
                provider: nil,
                phase: .idle,
                lastTransitionAt: .now,
                failure: nil
            )
        )

        appSettingsStore.send(.setLocalRealtimeServerEnabled(false))

        harness.send(
            SessionState(
                capability: .llm,
                connectionId: connectionB,
                provider: providerB,
                phase: .connecting,
                lastTransitionAt: .now,
                failure: nil
            )
        )

        guard let resumedEvent = await iterator.next() else {
            XCTFail("Expected sync event after disabling local mode")
            return
        }
        XCTAssertEqual(resumedEvent, .syncRequested(resetState: true))
        let resetsAfterResume = await syncState.resetCount()
        XCTAssertEqual(resetsAfterResume, 1)

        harness.send(
            SessionState(
                capability: .llm,
                connectionId: connectionB,
                provider: providerB,
                phase: .connected,
                lastTransitionAt: .now,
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
    private struct Hook: Sendable {
        var token: DisconnectHookToken
        var action: @Sendable () async -> Void
    }

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let stateStream: AsyncStream<SessionState>
    private let hooks = LockedValue<[UUID: Hook]>([:])
    private let latestConnectionId = LockedValue<UUID?>(nil)
    private let hookAdditionsCounter = LockedValue(0)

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
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            addBeforeDisconnectHook: { capability, action in
            guard capability == .llm,
                  let connectionId = self.latestConnectionId.get()
            else { return nil }
            let token = DisconnectHookToken(capability: .llm, connectionId: connectionId, hookId: UUID())
            self.hooks.withValue { storage in
                storage[token.hookId] = Hook(token: token, action: action)
            }
            self.hookAdditionsCounter.withValue { $0 += 1 }
            return token
        },
        removeBeforeDisconnectHook: { token in
            self.hooks.withValue { storage in
                _ = storage.removeValue(forKey: token.hookId)
            }
        },
        updateSelection: { _ in },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
    )
}

    func send(_ state: SessionState) {
        latestConnectionId.set(state.connectionId)
        stateContinuation.yield(state)
    }

    func finish() {
        stateContinuation.finish()
        hooks.set([:])
    }

    func hookAdditions() -> Int {
        hookAdditionsCounter.get()
    }

    func triggerBeforeDisconnect(reason: SessionDisconnectReason) async {
        let stored = hooks.get()
        guard stored.isEmpty == false else { return }
        for hook in stored.values {
            let context = DisconnectContext(token: hook.token, reason: reason)
            await CapabilitySessionDisconnectContext.$current.withValue(context) {
                await hook.action()
            }
        }
        hooks.set([:])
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
