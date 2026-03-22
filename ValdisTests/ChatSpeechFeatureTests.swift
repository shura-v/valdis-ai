@testable import Valdis
import ComposableArchitecture
import Foundation
import XCTest

@MainActor
final class ChatSpeechFeatureTests: XCTestCase {
    func testStopsOnTtsSelectionChange() async {
        let capabilityEvents = CapabilityEvents.live()
        let initialProviderID = UUID()
        let newProviderID = UUID()
        let initialVoiceID = "voice-a"
        let newVoiceID = "voice-b"
        let now = Date()

        let initialSelection = RoleSelectionRecord(
            capability: .tts,
            instanceId: initialProviderID,
            resourceID: initialVoiceID,
            paramsJSON: TTSParams(voiceID: initialVoiceID).toData() ?? Data(),
            updatedAt: now
        )
        let updatedSelection = RoleSelectionRecord(
            capability: .tts,
            instanceId: newProviderID,
            resourceID: newVoiceID,
            paramsJSON: TTSParams(voiceID: newVoiceID).toData() ?? Data(),
            updatedAt: now
        )

        let capabilityStore = Store(
            initialState: CapabilityStore.State(entries: [.tts: .init(selection: initialSelection)])
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { state, action in
                switch action {
                case let ._selectionChanged(capability, selection):
                    state.setSelection(selection, for: capability)
                    return .none
                default:
                    return .none
                }
            }
        }

        let stopFlag = StopFlag()
        var textToSpeech = TextToSpeechClient.test()
        textToSpeech.stop = {
            await stopFlag.mark()
        }

        let synthesisID = UUID()
        let store = TestStore(
            initialState: ChatSpeechFeature.State(
                status: .speaking,
                playbackKey: PlaybackKey(
                    conversationID: UUID(),
                    surface: .messages,
                    messageID: UUID(),
                    text: "Hello"
                ),
                activeSynthesisID: synthesisID,
                preparedProviderID: initialProviderID,
                preparedVoiceID: initialVoiceID
            )
        ) {
            ChatSpeechFeature()
        } withDependencies: { dependencies in
            dependencies.textToSpeech = textToSpeech
            dependencies.capabilitySessions = .noop
            dependencies.capabilityStoreDependency = CapabilityStoreDependency(
                resolve: {
                    @MainActor in capabilityStore
                }
            )
            dependencies.capabilityEvents = capabilityEvents
        }

        await store.send(.onAppear) { state in
            state.isObservingSession = true
        }

        await capabilityStore.send(._selectionChanged(.tts, updatedSelection)).finish()
        capabilityEvents.emit(.roleSelectionUpdated(.tts))

        await store.receive(.ttsSelectionUpdated(updatedSelection)) { state in
            state.status = .idle
            state.activeSynthesisID = nil
            state.playbackKey = PlaybackKey()
            state.currentAmplitude = 0
        }

        await store.send(.onDisappear) { state in
            state.isObservingSession = false
        }
        await store.finish()
        let wasStopped = await stopFlag.read()
        XCTAssertTrue(wasStopped)
    }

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

        let synthesisID = UUID()
        await store.send(.ttsEvent(.started(synthesisID))) { state in
            state.activeSynthesisID = synthesisID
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

        await store.send(.playbackFinished(synthesisID)) { state in
            state.activeSynthesisID = nil
            state.status = .idle
            state.playbackKey = PlaybackKey()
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

        let synthesisID = UUID()
        await store.send(.ttsEvent(.started(synthesisID))) { state in
            state.activeSynthesisID = synthesisID
            state.status = .speaking
            state.errorMessage = nil
        }

        await store.send(.stop) { state in
            state.status = .idle
            state.activeSynthesisID = nil
            state.playbackKey = PlaybackKey()
            state.currentAmplitude = 0
        }

        amplitudePair.continuation.yield(0.6)
        amplitudePair.continuation.finish()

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
        await store.send(.playbackFailed(error)) {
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
        await store.send(.playbackFailed(error)) {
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
