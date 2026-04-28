import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureSpeechResumeTests: XCTestCase {
    func testTtsFailedResumesAudioWhenPaused() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSuppressed = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        let error = AppError(code: .provider(.operationFailed))

        await store.send(.speech(.playbackErrorOccurred(error))) {
            $0.speech.errorMessage = error.userFacingMessage
            $0.speech.status = .idle
            $0.speech.playbackKey = PlaybackKey()
            $0.speech.currentAmplitude = 0
            $0.speech.isPlaybackPaused = false
        }
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSuppressed = false
        }
        await store.send(.speech(.playbackErrorOccurred(error)))
        await store.finish()
    }

    func testPlaybackIdleResumesOnlyOnce() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSuppressed = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.speech(.playbackStateUpdated(.idle)))
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSuppressed = false
        }

        await store.send(.speech(.playbackStateUpdated(.idle)))
        await store.finish()
    }

    func testPlaybackErrorResumesPlayback() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSuppressed = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        let error = AppError(code: .provider(.operationFailed))

        await store.send(.speech(.playbackErrorOccurred(error))) {
            $0.speech.errorMessage = error.userFacingMessage
            $0.speech.status = .idle
            $0.speech.playbackKey = PlaybackKey()
            $0.speech.currentAmplitude = 0
            $0.speech.isPlaybackPaused = false
        }
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSuppressed = false
        }
        await store.send(.speech(.playbackErrorOccurred(error)))
        await store.finish()
    }

    func testStopResumesOnlyWhenPaused() async {
        var initialState = ChatRootFeature.State()
        initialState.audio.isSuppressed = true

        let store = makeChatRootFeatureTestStore(initialState: initialState)

        await store.send(.speech(.stop))
        await store.receive(.audio(.resumeForPlayback)) {
            $0.audio.isSuppressed = false
        }

        await store.send(.speech(.stop))
        await store.finish()
    }
}
