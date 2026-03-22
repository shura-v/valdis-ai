import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatAudioFeatureTests: XCTestCase {
    func testRecordButtonStartsPrewarmAndRecording() async throws {
        let prewarmCalls = LockIsolated(0)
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
                ),
                .tts: SetupAggregator.CapabilityChannels(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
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
                ttsSupportsPause: { false },
                prewarmTtsForAudioInteraction: {
                    prewarmCalls.withValue { $0 += 1 }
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
            dependencies.uuid = .constant(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        }

        await store.send(.recordButtonTapped) {
            let intentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            let sttChannel = $0.sttSnapshot.channels[.stt]
            $0.recordingIntentID = intentID
            $0.recordingKey = ChatAudioFeature.RecordingKey(
                intentID: intentID,
                sttChannel: sttChannel,
                languageCode: $0.languageCode?.nonEmpty,
                conversationID: nil
            )
            $0.lifecycle = .starting
            $0.pendingMicReconnect = false
            $0.activeTranscriptionID = intentID
            $0.pendingStartID = intentID
        }

        XCTAssertEqual(prewarmCalls.value, 1)
        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [UUID(uuidString: "00000000-0000-0000-0000-000000000001")!])
    }

    func testPauseForPlaybackPausesActiveTranscription() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: true
        )

        await store.send(.pauseForPlayback) {
            $0.isSuppressed = true
        }
        await store.send(.onDisappear)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.pauseIDs.isEmpty)
        XCTAssertTrue(calls.resumeIDs.isEmpty)
        XCTAssertEqual(calls.suppressionValues, [true])
    }

    func testResumeForPlaybackResumesOnlyWhenRecording() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: true,
            isRecording: true
        )

        await store.send(.resumeForPlayback) {
            $0.isSuppressed = false
        }
        await store.send(.onDisappear)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.resumeIDs.isEmpty)
        XCTAssertEqual(calls.suppressionValues, [false])
    }

    func testResumeForPlaybackIgnoredWhenIdle() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: true,
            isRecording: false
        )

        await store.send(.resumeForPlayback) {
            $0.isSuppressed = false
        }
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.resumeIDs.isEmpty)
        XCTAssertEqual(calls.suppressionValues, [false])
    }

    func testStopEndsTranscriptionWhilePaused() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: true,
            isRecording: true
        )

        await store.send(.stopTapped) {
            $0.activeTranscriptionID = nil
            $0.recordingIntentID = nil
            $0.recordingKey = nil
            $0.lifecycle = .stopping
            $0.activeConversationId = nil
        }
        await store.receive(.stopCompleted) {
            $0.lifecycle = .idle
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
            $0.recordingIntentID = intentID
            $0.recordingKey = ChatAudioFeature.RecordingKey(
                intentID: intentID,
                sttChannel: sttChannel,
                languageCode: $0.languageCode?.nonEmpty,
                conversationID: nil
            )
            $0.lifecycle = .starting
            $0.activeTranscriptionID = intentID
            $0.pendingStartID = intentID
        }
        store.exhaustivity = .on
        let transcriptionID = try XCTUnwrap(store.state.activeTranscriptionID)

        await store.send(.stopTapped) {
            $0.activeTranscriptionID = nil
            $0.pendingStartID = nil
            $0.recordingIntentID = nil
            $0.recordingKey = nil
            $0.lifecycle = .stopping
        }
        await store.receive(.stopCompleted) {
            $0.lifecycle = .idle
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

        await store.send(.appWillResignActive)

        await store.send(.appDidBecomeActive)
        await store.finish()

        let calls = await capability.calls()
        XCTAssertTrue(calls.endIDs.isEmpty)
        XCTAssertEqual(calls.startIDs, [initialTranscriptionID])
        XCTAssertEqual(store.state.activeTranscriptionID, initialTranscriptionID)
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

    func testAudioInputUnavailableShowsBannerWhenRecordingIntentActive() async throws {
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: true
        )

        await store.send(.pauseForPlayback) {
            $0.isSuppressed = true
        }
        await store.send(.audioInputEvent(.unavailable)) {
            $0.microphoneStatus = .disconnected(
                message: "Microphone not available. Please enable a microphone."
            )
            $0.pendingMicReconnect = true
        }
        XCTAssertEqual(
            store.state.microphoneStatusMessage,
            "Microphone not available. Please enable a microphone."
        )
        XCTAssertEqual(store.state.activeTranscriptionID, transcriptionID)

        let calls = await capability.calls()
        XCTAssertTrue(calls.endIDs.isEmpty)
        await store.finish()
    }

    func testAudioInputUnavailableDoesNotShowBannerWithoutIntent() async throws {
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let (store, _) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: false
        )

        await store.send(.pauseForPlayback) {
            $0.isSuppressed = true
        }
        await store.send(.audioInputEvent(.unavailable)) {
            $0.microphoneStatus = .disconnected(
                message: "Microphone not available. Please enable a microphone."
            )
            $0.pendingMicReconnect = false
        }
        XCTAssertNil(store.state.microphoneStatusMessage)
        XCTAssertNil(store.state.recordingIntentID)
        await store.finish()
    }

    func testAudioInputAvailableRestartsWhenPendingIntent() async throws {
        let prewarmCalls = LockIsolated(0)
        let transcriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: true,
            prewarmCalls: prewarmCalls
        )

        await store.send(.pauseForPlayback) {
            $0.isSuppressed = true
        }
        await store.send(.audioInputEvent(.unavailable)) {
            $0.microphoneStatus = .disconnected(
                message: "Microphone not available. Please enable a microphone."
            )
            $0.pendingMicReconnect = true
        }
        let expectedTranscriptionID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        await store.send(.audioInputEvent(.available)) {
            $0.microphoneStatus = .ok
            $0.lifecycle = .starting
            $0.activeTranscriptionID = expectedTranscriptionID
            $0.pendingStartID = expectedTranscriptionID
            $0.pendingMicReconnect = false
        }

        let newTranscriptionID = store.state.activeTranscriptionID
        XCTAssertEqual(store.state.lifecycle, .starting)
        XCTAssertNotEqual(newTranscriptionID, transcriptionID)
        XCTAssertEqual(store.state.pendingStartID, newTranscriptionID)
        XCTAssertFalse(store.state.pendingMicReconnect)
        XCTAssertEqual(prewarmCalls.value, 1)

        await store.finish()
        let calls = await capability.calls()
        XCTAssertEqual(calls.endIDs, [transcriptionID, expectedTranscriptionID])
        XCTAssertEqual(calls.startIDs.last, newTranscriptionID)
        XCTAssertEqual(calls.startIDs.count, 2)
    }

    func testMicrophonePermissionDeniedPresentsOpenSettingsAlert() async {
        let presentedDescriptor = LockIsolated<AlertDescriptor?>(nil)
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.alertClient = AlertClient(
                present: { descriptor in
                    presentedDescriptor.setValue(descriptor)
                },
                dismiss: {}
            )
        }

        await store.send(.transcriptionEvent(.error(AppError(code: .stt(.microphonePermissionDenied))))) {
            $0.lifecycle = .failed(
                message: AppError(code: .stt(.microphonePermissionDenied)).userFacingMessage
            )
            $0.activeTranscriptionID = nil
            $0.pendingStartID = nil
            $0.pendingMicReconnect = false
        }

        let descriptor = presentedDescriptor.value
        XCTAssertEqual(descriptor?.title, "Microphone Access Needed")
        XCTAssertEqual(descriptor?.dismissTitle, "Cancel")
        XCTAssertEqual(descriptor?.primaryAction?.title, "Open Settings")
        XCTAssertEqual(descriptor?.primaryAction?.intent, .openMicrophoneSettings)
    }

    func testRecordButtonBlockedWhenTtsSetupHasIssue() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: false
        )
        store.exhaustivity = .off

        await store.send(
            .setupSnapshotUpdated(
                SetupAggregator.Snapshot(
                    channels: [
                        .stt: SetupAggregator.CapabilityChannels(
                            kind: .stt,
                            session: store.state.sessionState,
                            resourceID: "preferred",
                            resource: .ok,
                            params: .ok
                        ),
                        .tts: SetupAggregator.CapabilityChannels(
                            kind: .tts,
                            session: nil,
                            resourceID: "tts-model",
                            resource: .missing("TTS model not installed."),
                            params: .ok
                        )
                    ]
                )
            )
        )

        await store.send(.recordButtonTapped)
        XCTAssertEqual(store.state.lifecycle, .failed(message: "TTS model not installed."))

        await store.finish()
        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [transcriptionID])
    }

    func testRecordButtonBlockedWhileSpeechSetupSnapshotIsStillLoading() async throws {
        let transcriptionID = UUID()
        let (store, capability) = try await makeStore(
            transcriptionID: transcriptionID,
            isPaused: false,
            isRecording: false
        )
        store.exhaustivity = .off

        await store.send(
            .setupSnapshotUpdated(
                SetupAggregator.Snapshot(
                    channels: [
                        .stt: SetupAggregator.CapabilityChannels(
                            kind: .stt,
                            session: store.state.sessionState,
                            resourceID: "preferred",
                            resource: .ok,
                            params: .ok
                        )
                    ]
                )
            )
        )

        await store.send(.recordButtonTapped)
        XCTAssertEqual(store.state.lifecycle, .failed(message: "Speech setup is still loading."))

        await store.finish()
        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [transcriptionID])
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
                ),
                .tts: SetupAggregator.CapabilityChannels(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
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
            dependencies.defaults = .testValue
            dependencies.uuid = .constant(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
            dependencies.continuousClock = testClock
        }

        return (store, capability)
    }

    func makeStore(
        transcriptionID: UUID,
        isPaused: Bool,
        isRecording: Bool,
        prewarmCalls: LockIsolated<Int>? = nil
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
            state.recordingIntentID = UUID()
            state.recordingKey = ChatAudioFeature.RecordingKey(
                intentID: state.recordingIntentID!,
                sttChannel: nil,
                languageCode: nil,
                conversationID: nil
            )
            state.lifecycle = .recording
        }
        state.isSuppressed = isPaused
        state.sttSnapshot = SetupAggregator.Snapshot(
            channels: [
                .stt: SetupAggregator.CapabilityChannels(
                    kind: .stt,
                    session: sessionState,
                    resourceID: "preferred",
                    resource: .ok,
                    params: .ok
                ),
                .tts: SetupAggregator.CapabilityChannels(
                    kind: .tts,
                    session: nil,
                    resourceID: "voice",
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
                ttsSupportsPause: { false },
                prewarmTtsForAudioInteraction: {
                    prewarmCalls?.withValue { $0 += 1 }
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
    var suppressionValues: [Bool]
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
    private var suppressionValues: [Bool] = []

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

    nonisolated func setInputSuppressed(_ isSuppressed: Bool) async {
        await recordSuppression(isSuppressed)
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

    private func recordSuppression(_ isSuppressed: Bool) {
        suppressionValues.append(isSuppressed)
    }

    func calls() -> RecordingSttCalls {
        RecordingSttCalls(
            startIDs: startIDs,
            endIDs: endIDs,
            pauseIDs: pauseIDs,
            resumeIDs: resumeIDs,
            suppressionValues: suppressionValues
        )
    }
}
