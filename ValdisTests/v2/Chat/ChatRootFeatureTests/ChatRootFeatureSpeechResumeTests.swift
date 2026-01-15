import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureSpeechResumeTests: XCTestCase {
    func testTtsFailedResumesAudioWhenPaused() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSttSuppressedWhileTtsSpeaking = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        let synthesisID = UUID()
        let error = CapabilityError(code: .unknown, message: "failure")

        await store.send(.speech(.ttsEvent(.failed(synthesisID, error)))) {
            $0.speech.errorMessage = error.message
            $0.speech.status = .idle
            $0.speech.playbackKey = PlaybackKey()
            $0.speech.activeSynthesisID = nil
        }
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSttSuppressedWhileTtsSpeaking = false
        }

        await store.send(.speech(.ttsEvent(.failed(synthesisID, error))))
        await store.finish()
    }

    func testPlaybackFinishedResumesOnlyOnce() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSttSuppressedWhileTtsSpeaking = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.speech(.playbackFinished(nil)))
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSttSuppressedWhileTtsSpeaking = false
        }

        await store.send(.speech(.playbackFinished(nil)))
        await store.finish()
    }

    func testPlaybackFailedResumesOnlyWhenPaused() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSttSuppressedWhileTtsSpeaking = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        let error = CapabilityError(code: .unknown, message: "failed")

        await store.send(.speech(.playbackFailed(error))) {
            $0.speech.errorMessage = error.message
            $0.speech.status = .idle
            $0.speech.activeSynthesisID = nil
            $0.speech.playbackKey = PlaybackKey()
        }
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSttSuppressedWhileTtsSpeaking = false
        }

        await store.send(.speech(.playbackFailed(error)))
        await store.finish()
    }

    func testStopResumesOnlyWhenPaused() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSttSuppressedWhileTtsSpeaking = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.speech(.stop))
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSttSuppressedWhileTtsSpeaking = false
        }

        await store.send(.speech(.stop))
        await store.finish()
    }
}
