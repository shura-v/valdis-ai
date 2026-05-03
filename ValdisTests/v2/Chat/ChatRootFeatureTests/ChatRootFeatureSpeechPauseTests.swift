import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureSpeechPauseTests: XCTestCase {
    func testPlaybackRequestPausesAudioBeforeOwnerPreparing() async {
        let key = PlaybackKey(
            conversationID: UUID(),
            surface: .messages,
            messageID: UUID(),
            text: "Hello"
        )
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .messages, isAvatarSurfaceActive: false)
        )
        store.exhaustivity = .off

        await store.send(.speech(.setPlaybackKey(key))) {
            $0.speech.playbackKey = key
            $0.speech.isPlaybackPaused = false
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSuppressed)
        await store.finish()
    }

    func testTtsStartedPausesAudioInAudioMode() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .avatar, isAvatarSurfaceActive: true)
        )
        store.exhaustivity = .off

        await store.send(.speech(.playbackStateUpdated(.speaking))) {
            $0.speech.status = .speaking
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSuppressed)
        await store.finish()
    }

    func testTtsStartedPausesAudioInMessagesMode() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .messages, isAvatarSurfaceActive: false)
        )
        store.exhaustivity = .off

        await store.send(.speech(.playbackStateUpdated(.speaking))) {
            $0.speech.status = .speaking
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSuppressed)
        await store.finish()
    }

    func testRepeatedTtsStartedDoesNotPauseTwice() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .avatar, isAvatarSurfaceActive: true)
        )
        store.exhaustivity = .off

        await store.send(.speech(.playbackStateUpdated(.speaking))) {
            $0.speech.status = .speaking
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSuppressed)

        await store.send(.speech(.playbackStateUpdated(.speaking))) {
            $0.speech.errorMessage = nil
        }
        XCTAssertTrue(store.state.audio.isSuppressed)
        await store.finish()
    }
}
