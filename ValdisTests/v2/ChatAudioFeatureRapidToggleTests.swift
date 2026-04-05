import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatAudioFeatureRapidToggleTests: XCTestCase {
    func testRapidToggleStopsPendingTranscriptions() async throws {
        let (store, capability) = try makeStore()
        store.exhaustivity = .off

        await store.send(.onAppear)
        for _ in 0..<4 {
            await store.send(.recordButtonTapped)
            try await Task.sleep(nanoseconds: 50_000_000)

            await store.send(.stopTapped)
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 4)
        XCTAssertEqual(calls.endCount, 4)
    }

    func testStopDuringPendingStartEndsTranscriptionWithoutLeakingStart() async throws {
        let clock = TestClock<Duration>()
        let (store, capability) = try makeDelayedStartStore(clock: clock)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        await store.send(.stopTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        await clock.advance(by: .seconds(5))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 0)
    }

    func testDisappearCancelsPendingStart() async throws {
        let clock = TestClock<Duration>()
        let (store, capability) = try makeDelayedStartStore(clock: clock)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        await store.send(.onDisappear)
        await clock.advance(by: .seconds(5))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 0)
    }

    func testDisappearCancelsPendingPrewarmBeforeRecordingStarts() async throws {
        let clock = TestClock<Duration>()
        let (store, capability) = try makeDelayedPrewarmStore(clock: clock)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        await store.send(.onDisappear)
        await clock.advance(by: .seconds(5))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 0)
    }

    func testInvalidSetupDuringPendingPrewarmDoesNotOpenHiddenRecording() async throws {
        let clock = TestClock<Duration>()
        let (store, capability, setupSink) = try makeDelayedPrewarmStoreWithSetupStream(clock: clock)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }

        await setupSink.invalidate()
        await clock.advance(by: .seconds(5))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(
                    hasActiveRecording: false,
                    microphoneStatus: .ok,
                    lifecycle: .failed(message: "Configure speech recognition in Setup.")
                )
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .failed(message: "Configure speech recognition in Setup.")
        }

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 0)
    }

    func testRepeatedRecordTapDuringStartingDoesNotCancelInFlightStart() async throws {
        let clock = TestClock<Duration>()
        let (store, capability) = try makeDelayedStartStore(clock: clock)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        await clock.advance(by: .seconds(5))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
        XCTAssertEqual(calls.endCount, 0)
    }

    func testStopDuringDelayedSetupDoesNotRestoreStartingStateAfterCancellation() async throws {
        let clock = TestClock<Duration>()
        let (store, capability) = try makeDelayedSetupStore(clock: clock)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }

        await store.send(.stopTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.lifecycle = .stopping
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(
                    hasActiveRecording: false,
                    microphoneStatus: .ok,
                    lifecycle: .idle
                )
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }

        await clock.advance(by: .seconds(5))
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertNotEqual(store.state.lifecycle, .starting)
        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 0)
    }
}

private extension ChatAudioFeatureRapidToggleTests {
    func makeStore() throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        RapidToggleSttCapability
    ) {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
        let sessionState = SessionState(
            capability: .stt,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )
        let capability = RapidToggleSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let state = ChatAudioFeature.State()
        let setupSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: .init(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
                    resource: .ok,
                    params: .ok
                )
            ]
        )

        var capabilityStoreState = CapabilityStore.State()
        capabilityStoreState.setSelection(
            .init(
                capability: .stt,
                instanceId: snapshot.id,
                resourceID: "preferred",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            for: .stt
        )
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                subscribe: { AsyncStream { $0.finish() } },
                current: { setupSnapshot }
            )
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in try await body(sttSession, sessionState) },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: { }
            )
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: capabilityStoreState) {
                        Reduce { _, _ in .none }
                    }
                }
            )
            dependencies.defaults = .testValue
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability)
    }

    func makeDelayedStartStore(
        clock: TestClock<Duration>
    ) throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        DelayedStartSttCapability
    ) {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
        let sessionState = SessionState(
            capability: .stt,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )
        let capability = DelayedStartSttCapability(clock: clock)
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let state = ChatAudioFeature.State()
        let setupSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: .init(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
                    resource: .ok,
                    params: .ok
                )
            ]
        )

        var capabilityStoreState = CapabilityStore.State()
        capabilityStoreState.setSelection(
            .init(
                capability: .stt,
                instanceId: snapshot.id,
                resourceID: "preferred",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            for: .stt
        )
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                subscribe: { AsyncStream { $0.finish() } },
                current: { setupSnapshot }
            )
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in try await body(sttSession, sessionState) },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: { }
            )
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: capabilityStoreState) {
                        Reduce { _, _ in .none }
                    }
                }
            )
            dependencies.defaults = .testValue
            dependencies.continuousClock = clock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability)
    }

    func makeDelayedPrewarmStore(
        clock: TestClock<Duration>
    ) throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        RapidToggleSttCapability
    ) {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
        let sessionState = SessionState(
            capability: .stt,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )
        let capability = RapidToggleSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let state = ChatAudioFeature.State()
        let setupSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: .init(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
                    resource: .ok,
                    params: .ok
                )
            ]
        )

        var capabilityStoreState = CapabilityStore.State()
        capabilityStoreState.setSelection(
            .init(
                capability: .stt,
                instanceId: snapshot.id,
                resourceID: "preferred",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            for: .stt
        )
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                subscribe: { AsyncStream { $0.finish() } },
                current: { setupSnapshot }
            )
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in try await body(sttSession, sessionState) },
                withTtsSession: { _ in },
                prewarmTtsForAudioInteraction: {
                    do {
                        try await clock.sleep(for: .seconds(5))
                    } catch {
                        return
                    }
                },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: { }
            )
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: capabilityStoreState) {
                        Reduce { _, _ in .none }
                    }
                }
            )
            dependencies.defaults = .testValue
            dependencies.continuousClock = clock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability)
    }

    func makeDelayedPrewarmStoreWithSetupStream(
        clock: TestClock<Duration>
    ) throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        RapidToggleSttCapability,
        SetupSnapshotSink
    ) {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
        let sessionState = SessionState(
            capability: .stt,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )
        let capability = RapidToggleSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let state = ChatAudioFeature.State()
        let initialSetupSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: .init(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
                    resource: .ok,
                    params: .ok
                )
            ]
        )
        let invalidSetupSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: .init(
                    kind: .stt,
                    session: sessionState,
                    resourceID: nil,
                    resource: .ok,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
                    resource: .ok,
                    params: .ok
                )
            ]
        )
        let currentSetupSnapshot = LockIsolated(initialSetupSnapshot)
        let setupPair = AsyncStream.makeStream(of: SetupAggregator.Snapshot.self)
        let setupSink = SetupSnapshotSink(
            currentSnapshot: currentSetupSnapshot,
            invalidSnapshot: invalidSetupSnapshot,
            continuation: setupPair.continuation
        )

        var capabilityStoreState = CapabilityStore.State()
        capabilityStoreState.setSelection(
            .init(
                capability: .stt,
                instanceId: snapshot.id,
                resourceID: "preferred",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            for: .stt
        )
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                subscribe: { setupPair.stream },
                current: { currentSetupSnapshot.value }
            )
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in try await body(sttSession, sessionState) },
                withTtsSession: { _ in },
                prewarmTtsForAudioInteraction: {
                    do {
                        try await clock.sleep(for: .seconds(5))
                    } catch {
                        return
                    }
                },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: { }
            )
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: capabilityStoreState) {
                        Reduce { _, _ in .none }
                    }
                }
            )
            dependencies.defaults = .testValue
            dependencies.continuousClock = clock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability, setupSink)
    }

    func makeDelayedSetupStore(
        clock: TestClock<Duration>
    ) throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        RapidToggleSttCapability
    ) {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
        let sessionState = SessionState(
            capability: .stt,
            provider: snapshot,
            phase: .connected,
            failure: nil
        )
        let capability = RapidToggleSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let state = ChatAudioFeature.State()
        let setupSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: .init(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
                    resource: .ok,
                    params: .ok
                )
            ]
        )

        var capabilityStoreState = CapabilityStore.State()
        capabilityStoreState.setSelection(
            .init(
                capability: .stt,
                instanceId: snapshot.id,
                resourceID: "preferred",
                paramsJSON: Data(),
                updatedAt: Date()
            ),
            for: .stt
        )
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                subscribe: { AsyncStream { $0.finish() } },
                current: {
                    try? await clock.sleep(for: .seconds(5))
                    return setupSnapshot
                }
            )
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in try await body(sttSession, sessionState) },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: { }
            )
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: capabilityStoreState) {
                        Reduce { _, _ in .none }
                    }
                }
            )
            dependencies.defaults = .testValue
            dependencies.continuousClock = clock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability)
    }
}

private final actor SetupSnapshotSink: Sendable {
    private let currentSnapshot: LockIsolated<SetupAggregator.Snapshot>
    private let invalidSnapshot: SetupAggregator.Snapshot
    private let continuation: AsyncStream<SetupAggregator.Snapshot>.Continuation

    init(
        currentSnapshot: LockIsolated<SetupAggregator.Snapshot>,
        invalidSnapshot: SetupAggregator.Snapshot,
        continuation: AsyncStream<SetupAggregator.Snapshot>.Continuation
    ) {
        self.currentSnapshot = currentSnapshot
        self.invalidSnapshot = invalidSnapshot
        self.continuation = continuation
    }

    func invalidate() {
        currentSnapshot.setValue(invalidSnapshot)
        continuation.yield(invalidSnapshot)
    }
}

private struct RapidToggleSttCalls: Equatable, Sendable {
    var startCount: Int
    var endCount: Int
}

private final actor RapidToggleSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private var startCount = 0
    private var endCount = 0

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        _ = command
        await recordStart()
    }

    nonisolated func endTranscribe() async {
        await recordEnd()
    }

    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}
    nonisolated func events() -> AsyncStream<SttSessionEvent> { AsyncStream { _ in } }

    private func recordStart() { startCount += 1 }
    private func recordEnd() { endCount += 1 }

    func calls() -> RapidToggleSttCalls {
        .init(startCount: startCount, endCount: endCount)
    }
}

private final actor DelayedStartSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private let clock: TestClock<Duration>
    private var startCount = 0
    private var endCount = 0

    init(clock: TestClock<Duration>) {
        self.clock = clock
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        try await clock.sleep(for: .seconds(5))
        _ = command
        await recordStart()
    }

    nonisolated func endTranscribe() async {
        await recordEnd()
    }

    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}
    nonisolated func events() -> AsyncStream<SttSessionEvent> { AsyncStream { _ in } }

    private func recordStart() { startCount += 1 }
    private func recordEnd() { endCount += 1 }

    func calls() -> RapidToggleSttCalls {
        .init(startCount: startCount, endCount: endCount)
    }
}
