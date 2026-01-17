import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatAudioFeatureRapidToggleTests: XCTestCase {
    func testRapidToggleStopsPendingTranscriptions() async throws {
        let (store, capability) = try makeStore()
        let cycles = 6
        let intentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

        store.exhaustivity = .off
        for _ in 0..<cycles {
            await store.send(.recordButtonTapped) {
                let sttChannel = $0.sttSnapshot.channels[.stt]
                $0.recording.intentID = intentID
                $0.recording.key = ChatAudioFeature.RecordingKey(
                    intentID: intentID,
                    sttChannel: sttChannel,
                    languageCode: $0.languageCode?.nonEmpty,
                    conversationID: nil
                )
                $0.isPreparing = true
                $0.error = nil
                $0.activeTranscriptionID = intentID
                $0.pendingStartID = intentID
            }
            await store.send(.stopTapped) {
                $0.isSttSuppressedWhileTtsSpeaking = false
                $0.activeTranscriptionID = nil
                $0.pendingStartID = nil
                $0.recording.intentID = nil
                $0.recording.key = nil
                $0.isPreparing = true
                $0.error = nil
            }
            await store.receive(.stopCompleted) {
                $0.isPreparing = false
            }
        }
        await store.finish()

        let calls = await capability.calls()
        XCTAssertGreaterThanOrEqual(calls.startIDs.count, cycles)
        XCTAssertGreaterThanOrEqual(calls.endIDs.count, cycles)
        XCTAssertNil(store.state.activeTranscriptionID)
        XCTAssertNil(store.state.pendingStartID)
        XCTAssertFalse(store.state.isPreparing)
    }

    func testStopDuringPendingStartEndsTranscription() async throws {
        let testClock = TestClock<Duration>()
        let (store, capability) = try makeDelayedStartStore(clock: testClock)
        let intentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

        await store.send(.recordButtonTapped) {
            let sttChannel = $0.sttSnapshot.channels[.stt]
            $0.recording.intentID = intentID
            $0.recording.key = ChatAudioFeature.RecordingKey(
                intentID: intentID,
                sttChannel: sttChannel,
                languageCode: $0.languageCode?.nonEmpty,
                conversationID: nil
            )
            $0.isPreparing = true
            $0.error = nil
            $0.activeTranscriptionID = intentID
            $0.pendingStartID = intentID
        }
        await store.send(.stopTapped) {
            $0.isSttSuppressedWhileTtsSpeaking = false
            $0.activeTranscriptionID = nil
            $0.pendingStartID = nil
            $0.recording.intentID = nil
            $0.recording.key = nil
            $0.isPreparing = true
            $0.error = nil
        }
        await store.receive(.stopCompleted) {
            $0.isPreparing = false
        }
        await testClock.advance(by: .seconds(5))
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.startIDs.isEmpty)
        XCTAssertGreaterThanOrEqual(calls.endIDs.count, 1)
        XCTAssertNil(store.state.activeTranscriptionID)
        XCTAssertNil(store.state.pendingStartID)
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

        var state = ChatAudioFeature.State()
        state.sessionState = sessionState
        state.sttSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: SetupAggregator.CapabilityChannels(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                )
            ]
        )
        var capabilityStoreState = CapabilityStore.State()
        let selection = RoleSelectionRecord(
            capability: .stt,
            instanceId: snapshot.id,
            resourceID: "preferred",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        capabilityStoreState.setSelection(selection, for: .stt)
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test()
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in
                    try await body(sttSession, sessionState)
                },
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
            dependencies.defaults = DefaultsClient(
                getBool: { _ in nil },
                setBool: { _, _ in },
                observeBool: { _ in AsyncStream { $0.finish() } },
                getInt: { _ in nil },
                setInt: { _, _ in },
                observeInt: { _ in AsyncStream { $0.finish() } },
                getUUID: { _ in nil },
                setUUID: { _, _ in },
                observeUUID: { _ in AsyncStream { $0.finish() } },
                getString: { _ in nil },
                setString: { _, _ in },
                observeString: { _ in AsyncStream { $0.finish() } }
            )
            dependencies.uuid = .constant(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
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

        var state = ChatAudioFeature.State()
        state.sessionState = sessionState
        state.sttSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: SetupAggregator.CapabilityChannels(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                )
            ]
        )
        var capabilityStoreState = CapabilityStore.State()
        let selection = RoleSelectionRecord(
            capability: .stt,
            instanceId: snapshot.id,
            resourceID: "preferred",
            paramsJSON: Data(),
            updatedAt: Date()
        )
        capabilityStoreState.setSelection(selection, for: .stt)
        capabilityStoreState.setProviders([snapshot], for: .stt)

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test()
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in sessionState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { body in
                    try await body(sttSession, sessionState)
                },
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
            dependencies.defaults = DefaultsClient(
                getBool: { _ in nil },
                setBool: { _, _ in },
                observeBool: { _ in AsyncStream { $0.finish() } },
                getInt: { _ in nil },
                setInt: { _, _ in },
                observeInt: { _ in AsyncStream { $0.finish() } },
                getUUID: { _ in nil },
                setUUID: { _, _ in },
                observeUUID: { _ in AsyncStream { $0.finish() } },
                getString: { _ in nil },
                setString: { _, _ in },
                observeString: { _ in AsyncStream { $0.finish() } }
            )
            dependencies.uuid = .constant(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
            dependencies.continuousClock = clock
        }

        return (store, capability)
    }
}

private struct RapidToggleSttCalls: Equatable, Sendable {
    var startIDs: [UUID]
    var endIDs: [UUID]
}

private final actor RapidToggleSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private var startIDs: [UUID] = []
    private var endIDs: [UUID] = []

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        await recordStart(id: request.transcriptionID)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        await recordEnd(id: transcriptionID)
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    private func recordStart(id: UUID) {
        startIDs.append(id)
    }

    private func recordEnd(id: UUID) {
        endIDs.append(id)
    }

    func calls() -> RapidToggleSttCalls {
        RapidToggleSttCalls(
            startIDs: startIDs,
            endIDs: endIDs
        )
    }
}

private final actor DelayedStartSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private let clock: TestClock<Duration>
    private var startIDs: [UUID] = []
    private var endIDs: [UUID] = []

    init(clock: TestClock<Duration>) {
        self.clock = clock
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try await clock.sleep(for: .seconds(5))
        await recordStart(id: request.transcriptionID)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        await recordEnd(id: transcriptionID)
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    private func recordStart(id: UUID) {
        startIDs.append(id)
    }

    private func recordEnd(id: UUID) {
        endIDs.append(id)
    }

    func calls() -> RapidToggleSttCalls {
        RapidToggleSttCalls(
            startIDs: startIDs,
            endIDs: endIDs
        )
    }
}
