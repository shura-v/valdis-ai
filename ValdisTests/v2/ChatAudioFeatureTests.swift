import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatAudioFeatureTests: XCTestCase {
    func testRecordButtonStartsPrewarmAndRecording() async throws {
        let prewarmCalls = LockIsolated(0)
        let (store, capability) = try await makeStore(
            isRecording: false,
            isSuppressed: false,
            prewarmCalls: prewarmCalls
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(prewarmCalls.value, 1)
        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
    }

    func testStopEndsTranscription() async throws {
        let (store, capability) = try await makeStore(isRecording: true, isSuppressed: false)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.stopTapped)
        try await Task.sleep(nanoseconds: 50_000_000)
        _ = await capability.calls()
    }

    func testSecondRecordingAfterNormalStopStillReceivesTranscriptionEvents() async throws {
        let (store, capability) = try await makeStreamingStore()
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
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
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
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }

        await store.send(.recordButtonTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }
        await capability.emit(.transcription(.init(generation: 2, payload: .started)))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
        }

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 2)
        XCTAssertEqual(calls.endCount, 1)
    }

    func testPauseResumeOnlyUpdateSuppression() async throws {
        let (store, capability) = try await makeStore(isRecording: true, isSuppressed: false)
        store.exhaustivity = .off

        await store.send(.pauseForPlayback) {
            $0.isSuppressed = true
        }
        await store.send(.resumeForPlayback) {
            $0.isSuppressed = false
        }
        try await Task.sleep(nanoseconds: 300_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.pauseCount, 0)
        XCTAssertEqual(calls.resumeCount, 0)
        XCTAssertEqual(calls.suppressionValues, [true, false])
    }

    func testRuntimeTranscriptReadySendsDelegateAndStoresMessage() async throws {
        let (store, _) = try await makeStore(isRecording: false, isSuppressed: false)

        await store.send(.runtimeTranscriptReady("hello")) {
            $0.lastTranscriptMessage = "hello"
        }
        await store.receive(.delegate(.sendMessage("hello")))
    }

    func testStopWithoutLiveSessionClearsActiveRecording() async throws {
        let snapshot = makeProviderSnapshot()
        let disconnectedState = SessionState(
            capability: .stt,
            provider: snapshot,
            phase: .failed,
            failure: nil
        )
        let disconnectedSetupSnapshot = makeSetupSnapshot(sessionState: disconnectedState)

        var state = ChatAudioFeature.State()
        state.hasActiveRecording = true
        state.lifecycle = .recording

        let store = TestStore(initialState: state) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                current: { disconnectedSetupSnapshot }
            )
            dependencies.capabilitySessions = CapabilitySessionsClient(
                current: { _ in disconnectedState },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in throw AppError(code: .provider(.sessionUnavailable)) },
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
                    Store(initialState: .init()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
            dependencies.defaults = .testValue
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
        await store.send(.stopTapped)
    }

    func testOnDisappearCancelsTrailingTranscriptForwardingDuringStop() async throws {
        let (store, capability) = try await makeDelayedEndStreamingStore(
            isRecording: true,
            initialStateOverride: {
                var state = ChatAudioFeature.State()
                state.hasActiveRecording = true
                state.lifecycle = .recording
                return state
            }()
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.onDisappear)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.lifecycle = .stopping
        }

        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [.init(text: "hidden trailing speech")],
            languageCode: "en"
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .transcriptedSegments(snapshot))))
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertNil(store.state.lastTranscriptMessage)

        await capability.finishPendingEnd()
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
    }

    func testConfigChangeDuringStartingRestartsAfterStarted() async throws {
        let (store, capability) = try await makeStreamingStore()
        let initialConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        let restartedConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.activeConversationChanged(initialConversationID)) {
            $0.lastTranscriptMessage = nil
        }
        await store.send(.recordButtonTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }

        await store.send(.activeConversationChanged(restartedConversationID)) {
            $0.lastTranscriptMessage = nil
        }

        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.lifecycle = .stopping
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 2)
        XCTAssertEqual(calls.endCount, 1)
    }

    func testConfigChangeDuringStartingFailurePreservesQueuedRestart() async throws {
        let (store, capability) = try await makeDelayedFailThenRestartStore()
        let initialConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
        let restartedConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000013")!
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.activeConversationChanged(initialConversationID)) {
            $0.lastTranscriptMessage = nil
        }
        await store.send(.recordButtonTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }

        await store.send(.activeConversationChanged(restartedConversationID)) {
            $0.lastTranscriptMessage = nil
        }
        await capability.releaseFirstStartFailure()

        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
        }

        let startCount = await capability.startCount()
        XCTAssertEqual(startCount, 2)
    }

    func testTranscriptEventTransitionsStartingToRecordingWhenStartedEventIsMissed() async throws {
        let (store, capability) = try await makeStreamingStore()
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

        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [.init(text: "hello")],
            languageCode: "en"
        )
        await capability.emit(
            .transcription(.init(generation: 1, payload: .transcriptedSegments(snapshot)))
        )
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
        }
        await store.receive(.runtimeTranscriptReady("hello")) {
            $0.lastTranscriptMessage = "hello"
        }
        await store.receive(.delegate(.sendMessage("hello")))

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
    }

    func testImmediateStartEventsAreObservedWhenRecordingBeginsRightAfterAppear() async throws {
        let (store, capability) = try await makeImmediateStartEventStore()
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
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
        }
        await store.receive(.runtimeTranscriptReady("hello")) {
            $0.lastTranscriptMessage = "hello"
        }
        await store.receive(.delegate(.sendMessage("hello")))

        let startCount = await capability.calls()
        XCTAssertEqual(startCount, 1)
    }

    func testTrailingTranscriptionErrorAfterStopIsIgnored() async throws {
        let (store, capability) = try await makeStreamingStore()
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

        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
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
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }

        await capability.emit(
            .transcription(.init(generation: 1, payload: .error(AppError(code: .stt(.transcriptionFailed)))))
        )
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(store.state.lifecycle, .idle)
    }

    func testQueuedRestartSurvivesLateStopCompletion() async throws {
        let (store, capability) = try await makeDelayedEndStreamingStore()
        let initialConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000020")!
        let restartedConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000021")!
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.activeConversationChanged(initialConversationID)) {
            $0.lastTranscriptMessage = nil
        }
        await store.send(.recordButtonTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
        }

        await store.send(.activeConversationChanged(restartedConversationID)) {
            $0.lastTranscriptMessage = nil
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.lifecycle = .stopping
        }

        await capability.emit(.transcription(.init(generation: 1, payload: .finished)))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.state.lifecycle, .stopping)
        XCTAssertTrue(store.state.hasActiveRecording)

        await capability.finishPendingEnd()
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }

        XCTAssertEqual(store.state.lifecycle, .starting)
        XCTAssertTrue(store.state.hasActiveRecording)
    }

    func testMicReconnectDuringExplicitStopDoesNotRestartRecording() async throws {
        let audioInputPair = AsyncStream.makeStream(of: AudioInputAvailability.self)
        let (store, capability) = try await makeDelayedEndStreamingStore(
            isRecording: true,
            initialStateOverride: {
                var state = ChatAudioFeature.State()
                state.hasActiveRecording = true
                state.lifecycle = .recording
                state.microphoneStatus = .disconnected(
                    message: "Microphone not available. Please enable a microphone."
                )
                return state
            }(),
            audioInputStream: audioInputPair.stream
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.stopTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(
                    hasActiveRecording: true,
                    microphoneStatus: .disconnected(message: "Microphone not available. Please enable a microphone."),
                    lifecycle: .stopping
                )
            )
        ) {
            $0.lifecycle = .stopping
        }

        audioInputPair.continuation.yield(.available)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.microphoneStatus = .ok
        }

        await capability.finishPendingEnd()
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
    }

    func testConfigChangeDuringExplicitStopDoesNotRestartRecording() async throws {
        let languagePair = AsyncStream.makeStream(of: String?.self)
        let (store, capability) = try await makeDelayedEndStreamingStore(
            isRecording: true,
            initialStateOverride: {
                var state = ChatAudioFeature.State()
                state.hasActiveRecording = true
                state.lifecycle = .recording
                return state
            }(),
            languageCode: "en",
            languageCodeStream: languagePair.stream
        )
        store.exhaustivity = .off

        await store.send(.onAppear)

        await store.send(.stopTapped)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.lifecycle = .stopping
        }

        languagePair.continuation.yield("ru")
        try await Task.sleep(nanoseconds: 50_000_000)

        await capability.finishPendingEnd()
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
    }

    func testQueuedRestartWithInvalidatedSetupFailsAfterStop() async throws {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = StreamingSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )
        try await sttSession.startTranscribe(
            .init(modelID: "preferred", params: STTParams())
        )
        await capability.emit(.transcription(.init(generation: 1, payload: .started)))
        try await Task.sleep(nanoseconds: 50_000_000)

        let setupCalls = LockIsolated(0)
        let initialSetupSnapshot = makeSetupSnapshot(sessionState: sessionState)
        let invalidSetupSnapshot = makeInvalidSetupSnapshot(sessionState: sessionState)
        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let initialConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000060")!
        let restartedConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000061")!

        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording
        initialState.activeConversationID = initialConversationID

        let store = TestStore(initialState: initialState) {
            ChatAudioFeature()
        } withDependencies: { dependencies in
            dependencies.setupAggregator = .test(
                subscribe: { AsyncStream { $0.finish() } },
                current: {
                    let call = setupCalls.withValue { value in
                        value += 1
                        return value
                    }
                    return call == 1 ? initialSetupSnapshot : invalidSetupSnapshot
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
            dependencies.defaults = DefaultsClient.testValue
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .recording
        }
        await store.send(.activeConversationChanged(restartedConversationID))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .stopping)
            )
        ) {
            $0.lifecycle = .stopping
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }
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
        XCTAssertEqual(calls.startCount, 1)
        XCTAssertEqual(calls.endCount, 1)
    }

    func testOnAppearPreservesExistingRecordingStateForStop() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording

        let (store, capability) = try await makeStore(
            isRecording: true,
            isSuppressed: false,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.stopTapped)
        try await Task.sleep(nanoseconds: 50_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.endCount, 1)
    }

    func testOnAppearPreservesExistingConversationForActiveRecording() async throws {
        let conversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000030")!
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording
        initialState.activeConversationID = conversationID

        let (store, capability) = try await makeStreamingStore(
            isRecording: true,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.activeConversationChanged(conversationID)) {
            $0.lastTranscriptMessage = nil
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
        XCTAssertEqual(calls.endCount, 0)
    }

    func testRepeatedOnAppearDuringRecordingKeepsTranscriptionObservationAttached() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording

        let (store, capability) = try await makeStreamingStore(
            isRecording: true,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.onAppear)
        try await Task.sleep(nanoseconds: 50_000_000)

        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [.init(text: "hello again")],
            languageCode: "en"
        )
        await capability.emit(
            .transcription(.init(generation: 1, payload: .transcriptedSegments(snapshot)))
        )

        await store.receive(.runtimeTranscriptReady("hello again")) {
            $0.lastTranscriptMessage = "hello again"
        }
        await store.receive(.delegate(.sendMessage("hello again")))
    }

    func testResumeForPlaybackAfterReattachRestoresSuppression() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording
        initialState.isSuppressed = true

        let (store, capability) = try await makeStore(
            isRecording: true,
            isSuppressed: true,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.resumeForPlayback) {
            $0.isSuppressed = false
        }
        try await Task.sleep(nanoseconds: 300_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.suppressionValues, [true, false])
    }

    func testOnDisappearCancelsPendingResumeUnsuppress() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording
        initialState.isSuppressed = true

        let (store, capability) = try await makeStore(
            isRecording: true,
            isSuppressed: true,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.resumeForPlayback) {
            $0.isSuppressed = false
        }
        await store.send(.onDisappear)
        try await Task.sleep(nanoseconds: 300_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.suppressionValues, [true])
    }

    func testOnAppearResyncsLiveSuppressionToSeededState() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .recording
        initialState.isSuppressed = false

        let (store, capability) = try await makeStore(
            isRecording: true,
            isSuppressed: false,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await capability.setInputSuppressed(true)
        await store.send(.onAppear)
        try await Task.sleep(nanoseconds: 50_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.suppressionValues, [true, false])
    }

    func testOnAppearReseedsSharedRuntimeFromDefaultIdleState() async throws {
        let ownership = ChatAudioRuntime.Ownership()

        var recordingState = ChatAudioFeature.State()
        recordingState.hasActiveRecording = true
        recordingState.lifecycle = .recording
        recordingState.activeConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000040")
        recordingState.isSuppressed = true

        let (firstStore, _) = try await makeStore(
            isRecording: false,
            isSuppressed: true,
            initialStateOverride: recordingState,
            runtimeOwnership: ownership
        )
        firstStore.exhaustivity = .off
        await firstStore.send(.onAppear)
        await firstStore.finish()

        let (secondStore, capability) = try await makeStore(
            isRecording: false,
            isSuppressed: false,
            runtimeOwnership: ownership
        )
        secondStore.exhaustivity = .off

        await secondStore.send(.onAppear)
        await secondStore.send(.resumeForPlayback)
        await secondStore.send(.stopTapped)
        await secondStore.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 100_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.suppressionValues, [false])
        XCTAssertEqual(calls.endCount, 0)
        XCTAssertEqual(calls.startCount, 1)
    }

    func testDisappearThenImmediateReappearRestoresObservation() async throws {
        let ownership = ChatAudioRuntime.Ownership()

        let (firstStore, _) = try await makeStore(
            isRecording: false,
            isSuppressed: false,
            runtimeOwnership: ownership
        )
        firstStore.exhaustivity = .off
        await firstStore.send(.onAppear)
        await firstStore.send(.onDisappear)

        let (secondStore, _) = try await makeImmediateStartEventStore(runtimeOwnership: ownership)
        secondStore.exhaustivity = .off

        await secondStore.send(.onAppear)
        await secondStore.send(.recordButtonTapped)
        await secondStore.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .starting)
            )
        ) {
            $0.hasActiveRecording = true
            $0.lifecycle = .starting
        }
        await secondStore.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: true, microphoneStatus: .ok, lifecycle: .recording)
            )
        ) {
            $0.lifecycle = .recording
        }
        await secondStore.receive(.runtimeTranscriptReady("hello")) {
            $0.lastTranscriptMessage = "hello"
        }
        await secondStore.receive(.delegate(.sendMessage("hello")))
    }

    func testOnAppearReconcilesStaleFailedRecordingStateWhenSessionIsIdle() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .failed(
            message: "Couldn't stop speech recognition. Try stopping the recording again."
        )

        let (store, _) = try await makeStore(
            isRecording: false,
            isSuppressed: false,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
    }

    func testOnAppearReconcilesStaleStartingStateWhenSessionIsIdle() async throws {
        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .starting

        let (store, capability) = try await makeStore(
            isRecording: false,
            isSuppressed: false,
            initialStateOverride: initialState
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }

        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 100_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
    }

    func testOnAppearSharedOwnershipDoesNotResurrectStaleRuntimePhaseAfterSessionEnded() async throws {
        let ownership = ChatAudioRuntime.Ownership()
        var staleEngine = ChatAudioRuntime.EngineState()
        staleEngine.phase = .failed(
            message: "Couldn't stop speech recognition. Try stopping the recording again."
        )
        staleEngine.restartRequested = true
        staleEngine.awaitingStopCompletion = true
        staleEngine.activeConversationID = UUID(uuidString: "00000000-0000-0000-0000-000000000050")
        await ownership.stateOwner.replace(with: staleEngine)

        let (store, capability) = try await makeStore(
            isRecording: false,
            isSuppressed: false,
            runtimeOwnership: ownership
        )
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        )

        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 100_000_000)

        let calls = await capability.calls()
        XCTAssertEqual(calls.startCount, 1)
    }

    func testOnAppearStoppingSessionTransitionsToIdleWhenFinishedArrives() async throws {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = DelayedEndStreamingSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )
        try await sttSession.startTranscribe(.init(modelID: "preferred", params: STTParams()))
        Task {
            await sttSession.endTranscribe()
        }

        var initialState = ChatAudioFeature.State()
        initialState.hasActiveRecording = true
        initialState.lifecycle = .stopping

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)
        let store = TestStore(initialState: initialState) {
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
            dependencies.defaults = DefaultsClient.testValue
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }
        store.exhaustivity = .off

        await store.send(.onAppear)
        await capability.emit(.transcription(.init(generation: 1, payload: .finished)))
        await store.receive(
            .runtimeViewStateUpdated(
                .init(hasActiveRecording: false, microphoneStatus: .ok, lifecycle: .idle)
            )
        ) {
            $0.hasActiveRecording = false
            $0.lifecycle = .idle
        }
    }

    func testMicrophonePermissionErrorPresentsAlert() async throws {
        let alerts = LockIsolated<[AlertDescriptor]>([])
        let (store, _) = try await makeStore(isRecording: false, isSuppressed: false, alertSink: alerts)

        await store.send(
            .runtimeRecordingError(AppError(code: .stt(.microphonePermissionDenied)), modelID: nil)
        )

        XCTAssertEqual(alerts.value.count, 1)
        XCTAssertEqual(alerts.value.first?.title, "Microphone Access Needed")
    }

    func testWhisperStartFailureDeliveredThroughEventOnlyOnce() async throws {
        let alerts = LockIsolated<[AlertDescriptor]>([])
        let (store, _) = try await makeWhisperStartFailureStore(alertSink: alerts)
        store.exhaustivity = .off

        await store.send(.onAppear)
        await store.send(.recordButtonTapped)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(alerts.value.count, 1)
        XCTAssertEqual(alerts.value.first?.title, "Microphone Access Needed")
    }
}

private extension ChatAudioFeatureTests {
    func makeProviderSnapshot() -> ProviderSnapshot {
        .init(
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
    }

    func makeSessionState(snapshot: ProviderSnapshot) -> SessionState {
        .init(capability: .stt, provider: snapshot, phase: .connected, failure: nil)
    }

    func makeSetupSnapshot(sessionState: SessionState) -> SetupAggregator.Snapshot {
        .init(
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
    }

    func makeInvalidSetupSnapshot(sessionState: SessionState) -> SetupAggregator.Snapshot {
        .init(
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
    }

    func makeCapabilityStoreState(snapshot: ProviderSnapshot) -> CapabilityStore.State {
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
        return capabilityStoreState
    }

    func makeStore(
        isRecording: Bool,
        isSuppressed: Bool,
        initialStateOverride: ChatAudioFeature.State? = nil,
        prewarmCalls: LockIsolated<Int>? = nil,
        alertSink: LockIsolated<[AlertDescriptor]>? = nil,
        runtimeOwnership: ChatAudioRuntime.Ownership = .init()
    ) async throws -> (TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>, RecordingSttCapability) {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = RecordingSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )
        if isRecording {
            try await sttSession.startTranscribe(
                .init(modelID: "preferred", params: STTParams())
            )
        }

        var state = ChatAudioFeature.State()
        state.hasActiveRecording = isRecording
        state.lifecycle = isRecording ? .recording : .idle
        state.isSuppressed = isSuppressed
        if let initialStateOverride {
            state = initialStateOverride
        }

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let testClock = TestClock()
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)

        let store = TestStore(initialState: state) {
            ChatAudioFeature(runtimeOwnership: runtimeOwnership)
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
                ttsSupportsPause: { false },
                prewarmTtsForAudioInteraction: { prewarmCalls?.withValue { $0 += 1 } },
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
            dependencies.defaults = DefaultsClient.testValue
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
            if let alertSink {
                dependencies.alertClient.present = { descriptor in
                    alertSink.withValue { $0.append(descriptor) }
                }
            }
        }

        return (store, capability)
    }

    func makeStreamingStore(
        isRecording: Bool = false,
        initialStateOverride: ChatAudioFeature.State? = nil,
        audioInputStream: AsyncStream<AudioInputAvailability>? = nil,
        languageCode: String? = AppSettingsFeature.defaultLanguageCode(),
        languageCodeStream: AsyncStream<String?>? = nil,
        runtimeOwnership: ChatAudioRuntime.Ownership = .init()
    ) async throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        StreamingSttCapability
    ) {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = StreamingSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        if isRecording {
            try await sttSession.startTranscribe(
                .init(modelID: "preferred", params: STTParams())
            )
        }

        var state = ChatAudioFeature.State()
        state.hasActiveRecording = isRecording
        state.lifecycle = isRecording ? .recording : .idle
        if let initialStateOverride {
            state = initialStateOverride
        }

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let testClock = TestClock()
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)

        let store = TestStore(initialState: state) {
            ChatAudioFeature(runtimeOwnership: runtimeOwnership)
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
            var defaults = DefaultsClient.testValue
            defaults.getString = { key in
                guard key == .languageCode else { return nil }
                return languageCode
            }
            defaults.observeString = { key in
                guard key == .languageCode else { return AsyncStream { $0.finish() } }
                return languageCodeStream ?? AsyncStream { $0.finish() }
            }
            dependencies.defaults = defaults
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
            let stream = audioInputStream ?? AsyncStream { $0.finish() }
            dependencies.audioInputAvailability = .init(observe: { stream })
        }

        return (store, capability)
    }

    func makeDelayedEndStreamingStore(
        isRecording: Bool = false,
        initialStateOverride: ChatAudioFeature.State? = nil,
        audioInputStream: AsyncStream<AudioInputAvailability>? = nil,
        languageCode: String? = AppSettingsFeature.defaultLanguageCode(),
        languageCodeStream: AsyncStream<String?>? = nil,
        runtimeOwnership: ChatAudioRuntime.Ownership = .init()
    ) async throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        DelayedEndStreamingSttCapability
    ) {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = DelayedEndStreamingSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        if isRecording {
            try await sttSession.startTranscribe(
                .init(modelID: "preferred", params: STTParams())
            )
        }

        var state = ChatAudioFeature.State()
        state.hasActiveRecording = isRecording
        state.lifecycle = isRecording ? .recording : .idle
        if let initialStateOverride {
            state = initialStateOverride
        }

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let testClock = TestClock()
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)

        let store = TestStore(initialState: state) {
            ChatAudioFeature(runtimeOwnership: runtimeOwnership)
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
            var defaults = DefaultsClient.testValue
            defaults.getString = { key in
                guard key == .languageCode else { return nil }
                return languageCode
            }
            defaults.observeString = { key in
                guard key == .languageCode else { return AsyncStream { $0.finish() } }
                return languageCodeStream ?? AsyncStream { $0.finish() }
            }
            dependencies.defaults = defaults
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
            let stream = audioInputStream ?? AsyncStream { $0.finish() }
            dependencies.audioInputAvailability = .init(observe: { stream })
        }

        return (store, capability)
    }

    func makeImmediateStartEventStore(
        runtimeOwnership: ChatAudioRuntime.Ownership = .init()
    ) async throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        ImmediateStartEventSttCapability
    ) {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = ImmediateStartEventSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let testClock = TestClock()
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)

        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature(runtimeOwnership: runtimeOwnership)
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
            dependencies.defaults = DefaultsClient.testValue
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability)
    }

    func makeWhisperStartFailureStore(
        alertSink: LockIsolated<[AlertDescriptor]>
    ) async throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        WhisperStartFailureSttCapability
    ) {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = WhisperStartFailureSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let testClock = TestClock()
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)

        let store = TestStore(initialState: ChatAudioFeature.State()) {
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
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
            dependencies.alertClient.present = { descriptor in
                alertSink.withValue { $0.append(descriptor) }
            }
        }

        return (store, capability)
    }

    func makeDelayedFailThenRestartStore() async throws -> (
        TestStore<ChatAudioFeature.State, ChatAudioFeature.Action>,
        DelayedFailThenRestartSttCapability
    ) {
        let snapshot = makeProviderSnapshot()
        let sessionState = makeSessionState(snapshot: snapshot)
        let capability = DelayedFailThenRestartSttCapability()
        let sttSession = SttSession(
            snapshot: snapshot,
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let capabilityStoreState = makeCapabilityStoreState(snapshot: snapshot)
        let testClock = TestClock()
        let setupSnapshot = makeSetupSnapshot(sessionState: sessionState)

        let store = TestStore(initialState: ChatAudioFeature.State()) {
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
            dependencies.defaults = DefaultsClient.testValue
            dependencies.uuid = .incrementing
            dependencies.continuousClock = testClock
            dependencies.audioInputAvailability = .init(observe: { AsyncStream { $0.finish() } })
        }

        return (store, capability)
    }
}

private struct RecordingSttCalls: Equatable, Sendable {
    var startCount: Int
    var endCount: Int
    var pauseCount: Int
    var resumeCount: Int
    var suppressionValues: [Bool]
}

private final actor StreamingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation
    private var startCount = 0
    private var endCount = 0

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    init() {
        let pair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = pair.stream
        continuation = pair.continuation
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> { eventsStream }
    func emit(_ event: SttSessionEvent) { continuation.yield(event) }
    nonisolated func listModels(_ request: SttModelListRequest) async throws { _ = request }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        _ = command
        await recordStart()
    }

    nonisolated func endTranscribe() async {
        await recordEnd()
    }

    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}

    private func recordStart() { startCount += 1 }
    private func recordEnd() {
        endCount += 1
    }

    func calls() -> (startCount: Int, endCount: Int) {
        (startCount, endCount)
    }
}

private final actor DelayedEndStreamingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation
    private var startCount = 0
    private var endCount = 0
    private var pendingEndContinuation: CheckedContinuation<Void, Never>?

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    init() {
        let pair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = pair.stream
        continuation = pair.continuation
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> { eventsStream }
    func emit(_ event: SttSessionEvent) { continuation.yield(event) }
    nonisolated func listModels(_ request: SttModelListRequest) async throws { _ = request }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        _ = command
        await recordStart()
    }

    nonisolated func endTranscribe() async {
        await recordEndStart()
        await withCheckedContinuation { continuation in
            Task { await storePendingEndContinuation(continuation) }
        }
    }

    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}

    private func recordStart() { startCount += 1 }
    private func recordEndStart() { endCount += 1 }
    private func storePendingEndContinuation(_ continuation: CheckedContinuation<Void, Never>) {
        pendingEndContinuation = continuation
    }

    func finishPendingEnd() {
        let continuation = pendingEndContinuation
        pendingEndContinuation = nil
        continuation?.resume()
    }

    func calls() -> (startCount: Int, endCount: Int) {
        (startCount, endCount)
    }
}

private final actor ImmediateStartEventSttCapability: SttCapability, @unchecked Sendable {
    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation
    private var startCount = 0

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    init() {
        let pair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = pair.stream
        continuation = pair.continuation
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> { eventsStream }
    nonisolated func listModels(_ request: SttModelListRequest) async throws { _ = request }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        await recordStart()
        let snapshot = TranscriptionEvent.Snapshot(
            transcripts: [.init(text: "hello")],
            languageCode: "en"
        )
        continuation.yield(.transcription(.init(generation: command.generation, payload: .started)))
        continuation.yield(
            .transcription(.init(generation: command.generation, payload: .transcriptedSegments(snapshot)))
        )
    }

    nonisolated func endTranscribe() async {}
    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}

    private func recordStart() { startCount += 1 }

    func calls() -> Int {
        startCount
    }
}

private final actor RecordingSttCapability: SttCapability, @unchecked Sendable {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private var startCount = 0
    private var endCount = 0
    private var pauseCount = 0
    private var resumeCount = 0
    private var suppressionValues: [Bool] = []

    nonisolated func listModels(_ request: SttModelListRequest) async throws { _ = request }
    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        _ = command
        await recordStart()
    }
    nonisolated func endTranscribe() async { await recordEnd() }
    nonisolated func pauseTranscribe() async throws { await recordPause() }
    nonisolated func resumeTranscribe() async throws { await recordResume() }
    nonisolated func setInputSuppressed(_ isSuppressed: Bool) async { await recordSuppression(isSuppressed) }
    nonisolated func events() -> AsyncStream<SttSessionEvent> { AsyncStream { _ in } }

    private func recordStart() { startCount += 1 }
    private func recordEnd() {
        endCount += 1
    }
    private func recordPause() { pauseCount += 1 }
    private func recordResume() { resumeCount += 1 }
    private func recordSuppression(_ isSuppressed: Bool) { suppressionValues.append(isSuppressed) }

    func calls() -> RecordingSttCalls {
        .init(
            startCount: startCount,
            endCount: endCount,
            pauseCount: pauseCount,
            resumeCount: resumeCount,
            suppressionValues: suppressionValues
        )
    }
}

private final actor WhisperStartFailureSttCapability: SttCapability, @unchecked Sendable {
    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    init() {
        let pair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = pair.stream
        continuation = pair.continuation
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> { eventsStream }
    nonisolated func listModels(_ request: SttModelListRequest) async throws { _ = request }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        continuation.yield(
            .transcription(
                .init(
                    generation: command.generation,
                    payload: .error(AppError(code: .stt(.microphonePermissionDenied)))
                )
            )
        )
        throw AppError(code: .stt(.microphonePermissionDenied))
    }

    nonisolated func endTranscribe() async {}
    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}
}

private final actor DelayedFailThenRestartSttCapability: SttCapability, @unchecked Sendable {
    nonisolated let eventsStream: AsyncStream<SttSessionEvent>
    nonisolated let continuation: AsyncStream<SttSessionEvent>.Continuation
    private var startAttempts = 0
    private var pendingFirstFailure: CheckedContinuation<Void, Never>?

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    init() {
        let pair = AsyncStream.makeStream(of: SttSessionEvent.self)
        eventsStream = pair.stream
        continuation = pair.continuation
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> { eventsStream }
    nonisolated func listModels(_ request: SttModelListRequest) async throws { _ = request }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        let attempt = await recordStartAttempt()
        if attempt == 1 {
            await withCheckedContinuation { continuation in
                Task {
                    await storePendingFirstFailure(continuation)
                }
            }
            throw AppError(code: .stt(.modelNotInstalled))
        }

        continuation.yield(.transcription(.init(generation: command.generation, payload: .started)))
    }

    nonisolated func endTranscribe() async {}
    nonisolated func pauseTranscribe() async throws {}
    nonisolated func resumeTranscribe() async throws {}

    private func recordStartAttempt() -> Int {
        startAttempts += 1
        return startAttempts
    }

    private func storePendingFirstFailure(_ continuation: CheckedContinuation<Void, Never>) {
        pendingFirstFailure = continuation
    }

    func releaseFirstStartFailure() {
        let continuation = pendingFirstFailure
        pendingFirstFailure = nil
        continuation?.resume()
    }

    func startCount() -> Int {
        startAttempts
    }
}
