import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatAudioFeatureTests: XCTestCase {
    func testPauseForPlaybackPausesActiveTranscription() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: true
        )

        await store.send(.pauseForPlayback) {
            $0.isSttSuppressedWhileTtsSpeaking = true
        }
        await store.send(.onDisappear)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.pauseIDs, [transcriptionID])
        XCTAssertTrue(calls.resumeIDs.isEmpty)
    }

    func testResumeForPlaybackResumesOnlyWhenRecording() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: true,
            isRecording: true
        )

        await store.send(.resumeForPlayback) {
            $0.isSttSuppressedWhileTtsSpeaking = false
        }
        await store.send(.onDisappear)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.resumeIDs, [transcriptionID])
    }

    func testResumeForPlaybackIgnoredWhenIdle() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: true,
            isRecording: false
        )

        await store.send(.resumeForPlayback) {
            $0.isSttSuppressedWhileTtsSpeaking = false
        }
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.resumeIDs.isEmpty)
    }

    func testStopClearsPausedFlag() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: true,
            isRecording: true
        )

        await store.send(.stopTapped) {
            $0.isSttSuppressedWhileTtsSpeaking = false
            $0.activeTranscriptionID = nil
            $0.recording.intentID = nil
            $0.recording.key = nil
            $0.isPreparing = true
            $0.error = nil
            $0.activeConversationId = nil
        }
        await store.receive(.stopCompleted) {
            $0.isPreparing = false
        }
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.endIDs, [transcriptionID])
    }

    func testStopTappedCancelsTranscriptionStream() async throws {
        let (store, capability) = try await makeStreamingStore()
        store.exhaustivity = .off
        await store.send(.recordButtonTapped) {
            let intentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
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
        store.exhaustivity = .on
        let transcriptionID = try XCTUnwrap(store.state.activeTranscriptionID)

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

        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [.init(text: "hello")],
            languageCode: "en"
        )
        await capability.emit(
            .transcription(
                .init(
                    transcriptionID: transcriptionID,
                    event: .transcriptedSegments(snapshot)
                )
            )
        )
        await Task.yield()

        await store.finish()
    }

    func testLifecycleStopCancelsAndResumesRecording() async throws {
        let initialTranscriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: initialTranscriptionID,
            isPaused: false,
            isRecording: true
        )

        await store.send(.appWillResignActive) {
            $0.resumeRecordingAfterLifecycle = true
            $0.recording.intentID = nil
            $0.recording.key = nil
            $0.error = nil
            $0.isPreparing = false
            $0.isSttSuppressedWhileTtsSpeaking = false
            $0.activeTranscriptionID = nil
        }
        await store.receive(.stopCompleted)

        await store.send(.appDidBecomeActive) {
            let intentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            let transcriptionID = intentID
            let sttChannel = $0.sttSnapshot.channels[.stt]
            $0.resumeRecordingAfterLifecycle = false
            $0.recording.intentID = intentID
            $0.recording.key = ChatAudioFeature.RecordingKey(
                intentID: intentID,
                sttChannel: sttChannel,
                languageCode: $0.languageCode?.nonEmpty,
                conversationID: nil
            )
            $0.activeTranscriptionID = transcriptionID
            $0.pendingStartID = transcriptionID
            $0.isPreparing = true
            $0.error = nil
            $0.isSttSuppressedWhileTtsSpeaking = false
        }
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.endIDs.contains(initialTranscriptionID))
        XCTAssertEqual(calls.startIDs.count, 2)
        XCTAssertEqual(calls.startIDs.first, initialTranscriptionID)
        let resumedTranscriptionID = try XCTUnwrap(store.state.activeTranscriptionID)
        XCTAssertEqual(calls.startIDs.last, resumedTranscriptionID)
        XCTAssertTrue(calls.pauseIDs.isEmpty)
        XCTAssertTrue(calls.resumeIDs.isEmpty)
    }

    func testLifecycleNoAutoResumeWhenNotRecording() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: false
        )

        await store.send(.appWillResignActive)
        await store.send(.appDidBecomeActive)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [transcriptionID])
        XCTAssertTrue(calls.endIDs.isEmpty)
        XCTAssertTrue(calls.pauseIDs.isEmpty)
        XCTAssertTrue(calls.resumeIDs.isEmpty)
    }
}

private extension ChatAudioFeatureTests {
    func makeStreamingStore() async throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        StreamingSttCapability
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
        let capability = StreamingSttCapability()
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

        let testClock = TestClock()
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
            dependencies.continuousClock = testClock
        }

        return (store, capability)
    }

    func makeStore(
        transcriptionID: UUID,
        isPaused: Bool,
        isRecording: Bool
    ) async throws -> (TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>, RecordingSttCapability) {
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
        let capability = RecordingSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )
        try await sttSession.startTranscribe(
            SttTranscriptionRequest(
                transcriptionID: transcriptionID,
                modelID: "preferred",
                params: STTParams()
            )
        )

        var state = ChatAudioFeature.State()
        state.sessionState = sessionState
        state.activeTranscriptionID = isRecording ? transcriptionID : nil
        if isRecording {
            state.recording.intentID = UUID()
            state.recording.key = ChatAudioFeature.RecordingKey(
                intentID: state.recording.intentID!,
                sttChannel: nil,
                languageCode: nil,
                conversationID: nil
            )
        }
        state.isSttSuppressedWhileTtsSpeaking = isPaused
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

        let testClock = TestClock()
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
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
        }

        return (store, capability)
    }
}

private struct RecordingSttCalls: Equatable, Sendable {
    var startIDs: [UUID]
    var endIDs: [UUID]
    var pauseIDs: [UUID]
    var resumeIDs: [UUID]
}

private final actor StreamingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    init() {
        let streamPair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = streamPair.stream
        continuation = streamPair.continuation
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        eventsStream
    }

    func emit(_ event: SttSessionEvent) {
        continuation.yield(event)
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        _ = request
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        _ = transcriptionID
    }
}

private final actor RecordingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private var startIDs: [UUID] = []
    private var endIDs: [UUID] = []
    private var pauseIDs: [UUID] = []
    private var resumeIDs: [UUID] = []

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        await recordListModels(request)
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        await recordStart(id: request.transcriptionID)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        await recordEnd(id: transcriptionID)
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        await recordPause(id: transcriptionID)
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        await recordResume(id: transcriptionID)
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    private func recordListModels(_ request: SttModelListRequest) async {
        _ = request
    }

    private func recordStart(id: UUID) {
        startIDs.append(id)
    }

    private func recordEnd(id: UUID) {
        endIDs.append(id)
    }

    private func recordPause(id: UUID) {
        pauseIDs.append(id)
    }

    private func recordResume(id: UUID) {
        resumeIDs.append(id)
    }

    func calls() -> RecordingSttCalls {
        RecordingSttCalls(
            startIDs: startIDs,
            endIDs: endIDs,
            pauseIDs: pauseIDs,
            resumeIDs: resumeIDs
        )
    }
}
