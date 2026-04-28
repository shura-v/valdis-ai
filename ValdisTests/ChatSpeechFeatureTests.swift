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
