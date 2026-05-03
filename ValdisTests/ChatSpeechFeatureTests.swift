@testable import Valdis
import ComposableArchitecture
import Foundation
import XCTest

@MainActor
final class ChatSpeechFeatureTests: XCTestCase {
    func testAmplitudeUpdatesAndResetsOnFinish() async {
        let amplitudePair = AsyncStream<Double>.makeStream(bufferingPolicy: .unbounded)
        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.amplitudeStream = { amplitudePair.stream }

        let store = TestStore(initialState: ChatSpeechFeature.State()) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.playbackStateUpdated(.speaking)) { state in
            state.status = .speaking
            state.errorMessage = nil
        }

        amplitudePair.continuation.yield(0.8)
        await store.receive(.amplitudeUpdated(0.8)) { state in
            state.currentAmplitude = 0.8
        }

        amplitudePair.continuation.finish()
        await store.receive(.amplitudeUpdated(0)) { state in
            state.currentAmplitude = 0
        }

        await store.send(.playbackStateUpdated(.idle)) { state in
            state.status = .idle
            state.playbackKey = PlaybackKey()
            state.currentAmplitude = 0
            state.isPlaybackPaused = false
        }

        await store.finish()
    }

    func testAmplitudeCancelledOnStop() async {
        let amplitudePair = AsyncStream<Double>.makeStream(bufferingPolicy: .unbounded)
        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.amplitudeStream = { amplitudePair.stream }

        let store = TestStore(initialState: ChatSpeechFeature.State()) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.playbackStateUpdated(.speaking)) { state in
            state.status = .speaking
            state.errorMessage = nil
        }

        await store.send(.stop)
        await store.send(.playbackStateUpdated(.stopping)) { state in
            state.status = .stopping
            state.isPlaybackPaused = false
        }

        amplitudePair.continuation.finish()
        await store.send(.playbackStateUpdated(.idle)) { state in
            state.status = .idle
            state.playbackKey = PlaybackKey()
            state.currentAmplitude = 0
            state.isPlaybackPaused = false
        }

        await store.finish()
    }

    func testPlaybackFailedUsesScopedTtsVoiceMessage() async {
        let store = TestStore(initialState: ChatSpeechFeature.State()) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = .test()
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        let error = AppError(code: .tts(.voiceNotSelected))
        await store.send(.playbackErrorOccurred(error)) {
            $0.status = .idle
            $0.playbackKey = PlaybackKey()
            $0.errorMessage = "No TTS voice is selected. Choose a TTS voice and try again."
            $0.currentAmplitude = 0
            $0.isPlaybackPaused = false
        }
    }

    func testPlaybackFailedUsesScopedTtsSessionMessage() async {
        let store = TestStore(initialState: ChatSpeechFeature.State()) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = .test()
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        let error = AppError(code: .session(.unavailable(.tts)))
        await store.send(.playbackErrorOccurred(error)) {
            $0.status = .idle
            $0.playbackKey = PlaybackKey()
            $0.errorMessage = "TTS session is unavailable. Reconnect TTS and try again."
            $0.currentAmplitude = 0
            $0.isPlaybackPaused = false
        }
    }

    func testDismissErrorClearsSpeechError() async {
        let store = TestStore(
            initialState: ChatSpeechFeature.State(
                errorMessage: "The selected TTS provider is misconfigured. Check the selected TTS provider configuration and try again."
            )
        ) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = .test()
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.dismissError) {
            $0.errorMessage = nil
        }
    }

    func testConnectedSessionWithoutPauseSupportDisablesPause() async {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let sessionState = SessionState(
            capability: .tts,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.supportsPause = { false }

        let store = TestStore(
            initialState: ChatSpeechFeature.State(
                status: .speaking,
                isPlaybackPaused: true,
                isPauseSupported: true
            )
        ) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(initialState: CapabilityStore.State()) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.sessionStateUpdated(sessionState)) {
            $0.sessionState = sessionState
        }
        await store.receive(.pauseSupportUpdated(false)) {
            $0.isPauseSupported = false
            $0.isPlaybackPaused = false
        }
    }

    func testSetPlaybackKeyWhileStoppingStillStartsPlayback() async throws {
        let providerID = UUID()
        let playbackKey = PlaybackKey(
            conversationID: UUID(),
            surface: .messages,
            messageID: UUID(),
            text: "Hello again"
        )
        let recorder = SpeechInvocationRecorder()
        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.prepare = { _, _, _ in
            await recorder.recordPrepare()
        }
        textToSpeech.speak = { text in
            await recorder.recordSpeak(text)
            return AsyncStream { continuation in
                continuation.finish()
            }
        }

        let store = TestStore(
            initialState: ChatSpeechFeature.State(
                status: .stopping,
                playbackKey: playbackKey
            )
        ) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(
                        initialState: CapabilityStore.State(
                            entries: [
                                .tts: .init(
                                    selection: RoleSelectionRecord(
                                        capability: .tts,
                                        instanceId: providerID,
                                        resourceID: "voice-1",
                                        paramsJSON: try! XCTUnwrap(TTSParams(voiceID: "voice-1").toData()),
                                        updatedAt: .now
                                    )
                                )
                            ]
                        )
                    ) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.setPlaybackKey(playbackKey))
        await store.finish()

        let counts = await recorder.snapshot()
        XCTAssertEqual(counts.prepareCount, 1)
        XCTAssertEqual(counts.spokenTexts, ["Hello again"])
    }

    func testSanitizedEmptyPlaybackReturnsToIdle() async {
        let providerID = UUID()
        let playbackKey = PlaybackKey(
            conversationID: UUID(),
            surface: .messages,
            messageID: UUID(),
            text: "🙂🙂🙂"
        )
        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.prepare = { _, _, _ in }
        textToSpeech.speak = { _ in
            XCTFail("speak should not be called when sanitized text is empty")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }

        let store = TestStore(
            initialState: ChatSpeechFeature.State()
        ) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(
                        initialState: CapabilityStore.State(
                            entries: [
                                .tts: .init(
                                    selection: RoleSelectionRecord(
                                        capability: .tts,
                                        instanceId: providerID,
                                        resourceID: "voice-1",
                                        paramsJSON: try! XCTUnwrap(TTSParams(voiceID: "voice-1").toData()),
                                        updatedAt: .now
                                    )
                                )
                            ]
                        )
                    ) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.setPlaybackKey(playbackKey)) {
            $0.playbackKey = playbackKey
            $0.isPlaybackPaused = false
        }
        await store.receive(.playbackStateUpdated(.idle)) {
            $0.status = .idle
            $0.playbackKey = PlaybackKey()
            $0.currentAmplitude = 0
            $0.isPlaybackPaused = false
        }
        await store.finish()
    }

    func testDuplicatePlaybackKeyWhileIdleDoesNotRestartPlayback() async throws {
        let providerID = UUID()
        let playbackKey = PlaybackKey(
            conversationID: UUID(),
            surface: .messages,
            messageID: UUID(),
            text: "Hello again"
        )
        let recorder = SpeechInvocationRecorder()
        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.prepare = { _, _, _ in
            await recorder.recordPrepare()
        }
        textToSpeech.speak = { text in
            await recorder.recordSpeak(text)
            return AsyncStream { continuation in
                continuation.finish()
            }
        }

        let store = TestStore(
            initialState: ChatSpeechFeature.State()
        ) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in
                    Store(
                        initialState: CapabilityStore.State(
                            entries: [
                                .tts: .init(
                                    selection: RoleSelectionRecord(
                                        capability: .tts,
                                        instanceId: providerID,
                                        resourceID: "voice-1",
                                        paramsJSON: try! XCTUnwrap(TTSParams(voiceID: "voice-1").toData()),
                                        updatedAt: .now
                                    )
                                )
                            ]
                        )
                    ) {
                        Reduce { _, _ in .none }
                    }
                }
            )
        }

        await store.send(.setPlaybackKey(playbackKey)) {
            $0.playbackKey = playbackKey
            $0.isPlaybackPaused = false
        }
        await store.send(.setPlaybackKey(playbackKey))
        await store.finish()

        let counts = await recorder.snapshot()
        XCTAssertEqual(counts.prepareCount, 1)
        XCTAssertEqual(counts.spokenTexts, ["Hello again"])
    }
}

private actor StopFlag {
    private var value = false

    func mark() {
        value = true
    }

    func read() -> Bool {
        value
    }
}

private actor SpeechInvocationRecorder {
    private var prepareCount = 0
    private var spokenTexts: [String] = []

    func recordPrepare() {
        prepareCount += 1
    }

    func recordSpeak(_ text: String) {
        spokenTexts.append(text)
    }

    func snapshot() -> (prepareCount: Int, spokenTexts: [String]) {
        (prepareCount, spokenTexts)
    }
}
