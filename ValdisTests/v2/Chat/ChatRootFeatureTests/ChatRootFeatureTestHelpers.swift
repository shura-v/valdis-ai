import ComposableArchitecture

@testable import Valdis

@MainActor
func makeChatRootFeatureTestStore(
    initialState: ChatRootFeature.State
) -> TestStore<ChatRootFeature.State, ChatRootFeature.Action> {
    TestStore(initialState: initialState) {
        ChatRootFeature()
    } withDependencies: {
        $0.chatSettings = .testValue
        $0.historyPipeline = .unimplemented
        $0.capabilitySessions = .noop
        $0.messages = .testValue
        $0.textToSpeech = .test(
            amplitudeStream: {
                AsyncStream { continuation in
                    Task {
                        try? await Task.sleep(for: .milliseconds(1))
                        continuation.yield(0)
                        continuation.finish()
                    }
                }
            }
        )
    }
}
