import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureSpeechPauseTests: XCTestCase {
    func testTtsStartedPausesAudioInAudioMode() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(interaction: .audio)
        )

        let synthesisID = UUID()

        await store.send(.speech(.ttsEvent(.started(synthesisID)))) {
            $0.speech.status = .speaking
            $0.speech.activeSynthesisID = synthesisID
            $0.speech.errorMessage = nil
        }
        await store.receive(.audio(.pauseForPlayback)) {
            $0.audio.isPausedForPlayback = true
        }
        await store.finish()
    }

    func testTtsStartedIgnoredWhenNotInAudioMode() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(interaction: .text)
        )

        let synthesisID = UUID()
        await store.send(.speech(.ttsEvent(.started(synthesisID)))) {
            $0.speech.status = .speaking
            $0.speech.activeSynthesisID = synthesisID
            $0.speech.errorMessage = nil
        }
        await store.finish()
    }

    func testRepeatedTtsStartedDoesNotPauseTwice() async {
        let store = makeChatRootFeatureTestStore(
            initialState: ChatRootFeature.State(interaction: .audio)
        )

        let firstID = UUID()
        await store.send(.speech(.ttsEvent(.started(firstID)))) {
            $0.speech.status = .speaking
            $0.speech.activeSynthesisID = firstID
            $0.speech.errorMessage = nil
        }
        await store.receive(.audio(.pauseForPlayback)) {
            $0.audio.isPausedForPlayback = true
        }

        let secondID = UUID()
        await store.send(.speech(.ttsEvent(.started(secondID)))) {
            $0.speech.activeSynthesisID = secondID
            $0.speech.errorMessage = nil
        }
        await store.finish()
    }
}
