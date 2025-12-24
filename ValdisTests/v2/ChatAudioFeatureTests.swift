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
            $0.isPausedForPlayback = true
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
            $0.isPausedForPlayback = false
        }
        await store.send(.onDisappear)
        await store.skipInFlightEffects()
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
            $0.isPausedForPlayback = false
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
            $0.isPausedForPlayback = false
            $0.activeTranscriptionID = nil
            $0.recording.intentID = nil
            $0.recording.key = nil
            $0.isPreparing = true
            $0.previewText = ""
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

    func testTranscriptionForwardsNonServiceText() async {
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        }

        let snapshot = makeSnapshot("Hello there")

        await store.send(.transcriptionEvent(.transcriptedSegments(snapshot))) {
            $0.previewText = "Hello there"
        }
        await store.receive(.delegate(.sendMessage("Hello there")))
        await store.finish()
    }

    func testTranscriptionIgnoresBracketedServiceNote() async {
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        }

        let snapshot = makeSnapshot("[music]")

        await store.send(.transcriptionEvent(.transcriptedSegments(snapshot)))
        await store.finish()
    }

    func testTranscriptionIgnoresEllipsisWithThreeDots() async {
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        }

        let snapshot = makeSnapshot("Continuation...")

        await store.send(.transcriptionEvent(.transcriptedSegments(snapshot)))
        await store.finish()
    }

    func testTranscriptionIgnoresEllipsisWithUnicode() async {
        let store = TestStore(initialState: ChatAudioFeature.State()) {
            ChatAudioFeature()
        }

        let snapshot = makeSnapshot("Continuation\u{2026}")

        await store.send(.transcriptionEvent(.transcriptedSegments(snapshot)))
        await store.finish()
    }
}

private extension ChatAudioFeatureTests {
    func makeSnapshot(_ text: String) -> TranscriptionEvent.Snapshot {
        TranscriptionEvent.Snapshot(
            transcripts: [TranscriptionEvent.Segment(text: text)],
            languageCode: nil
        )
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
        state.isPausedForPlayback = isPaused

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
                refreshInventory: { _ in }
            )
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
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
