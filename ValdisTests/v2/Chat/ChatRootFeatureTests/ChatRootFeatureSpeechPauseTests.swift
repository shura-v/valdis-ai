import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureSpeechPauseTests: XCTestCase {
    func testTtsStartedPausesAudioInAudioMode() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .avatar, isAvatarSurfaceActive: true)
        )
        store.exhaustivity = .off

        let synthesisID = UUID()

        await store.send(.speech(.ttsEvent(.started(synthesisID)))) {
            $0.speech.status = .speaking
            $0.speech.activeSynthesisID = synthesisID
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSttSuppressedWhileTtsSpeaking)
        await store.finish()
    }

    func testTtsStartedPausesAudioInMessagesMode() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .messages, isAvatarSurfaceActive: false)
        )
        store.exhaustivity = .off

        let synthesisID = UUID()
        await store.send(.speech(.ttsEvent(.started(synthesisID)))) {
            $0.speech.status = .speaking
            $0.speech.activeSynthesisID = synthesisID
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSttSuppressedWhileTtsSpeaking)
        await store.finish()
    }

    func testRepeatedTtsStartedDoesNotPauseTwice() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(surface: .avatar, isAvatarSurfaceActive: true)
        )
        store.exhaustivity = .off

        let firstID = UUID()
        await store.send(.speech(.ttsEvent(.started(firstID)))) {
            $0.speech.status = .speaking
            $0.speech.activeSynthesisID = firstID
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertTrue(store.state.audio.isSttSuppressedWhileTtsSpeaking)

        let secondID = UUID()
        await store.send(.speech(.ttsEvent(.started(secondID)))) {
            $0.speech.activeSynthesisID = secondID
            $0.speech.errorMessage = nil
        }
        await store.skipReceivedActions()
        XCTAssertEqual(store.state.speech.activeSynthesisID, secondID)
        XCTAssertTrue(store.state.audio.isSttSuppressedWhileTtsSpeaking)
        await store.finish()
    }
}
