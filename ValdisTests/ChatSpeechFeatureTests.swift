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
}
