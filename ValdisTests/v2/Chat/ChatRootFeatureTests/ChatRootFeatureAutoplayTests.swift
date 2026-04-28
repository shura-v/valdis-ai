import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureAutoplayTests: XCTestCase {
    func testAutoplayOnStreamingToIdle() async {
        let conversationID = UUID()
        let assistantMessageID = UUID()
        let now = Date()

        var initialState = ChatRootFeature.State()
        initialState.surface = .avatar
        initialState.isAvatarSurfaceActive = true

        let assistantSnapshot = MessageSnapshot(
            id: assistantMessageID,
            conversationId: conversationID,
            seq: 1,
            role: .assistant,
            text: "Hello",
            createdAt: now,
            updatedAt: now
        )

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages.latestMessages = { _, _ in [assistantSnapshot] }
            $0.textToSpeech = .test()
            let streamingSnapshot = ConversationSnapshot(
                id: conversationID,
                title: nil,
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
            let idleSnapshot = ConversationSnapshot(
                id: conversationID,
                title: nil,
                createdAt: now,
                lastActivityAt: now,
                state: .idle
            )
            $0.conversations.observe = { _, _ in
                AsyncStream { continuation in
                    continuation.yield(streamingSnapshot)
                    continuation.yield(idleSnapshot)
                    continuation.finish()
                }
            }
            $0.capabilityStoreDependency = .init(resolve: {
                @MainActor in
                let ttsParams = TTSParams(voiceID: "test-voice")
                let selection = RoleSelectionRecord(
                    capability: .tts,
                    instanceId: UUID(),
                    resourceID: ttsParams.voiceID ?? "",
                    paramsJSON: ttsParams.toData() ?? Data(),
                    updatedAt: now
                )
                let state = CapabilityStore.State(
                    entries: [.tts: .init(selection: selection)]
                )
                return Store(initialState: state) {
                    Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
                }
            })
        }
        store.exhaustivity = .off

        await store.send(.conversation(.setActiveConversation(conversationID)))
        await store.skipReceivedActions()
        XCTAssertEqual(store.state.wasStreaming, false)
    }

    func testAutoplaySkippedForSilentMessagesSurface() async {
        let conversationID = UUID()
        let assistantMessageID = UUID()
        let now = Date()

        var initialState = ChatRootFeature.State()
        initialState.surface = .messages
        initialState.isAvatarSurfaceActive = false

        let assistantSnapshot = MessageSnapshot(
            id: assistantMessageID,
            conversationId: conversationID,
            seq: 1,
            role: .assistant,
            text: "Hello",
            createdAt: now,
            updatedAt: now
        )

        let store = TestStore(initialState: initialState) {
            ChatRootFeature()
        } withDependencies: {
            $0.chatSettings = .testValue
            $0.historyPipeline = .unimplemented
            $0.capabilitySessions = .noop
            $0.messages.latestMessages = { _, _ in [assistantSnapshot] }
            $0.textToSpeech = .test()
            let streamingSnapshot = ConversationSnapshot(
                id: conversationID,
                title: nil,
                createdAt: now,
                lastActivityAt: now,
                state: .streaming
            )
            let idleSnapshot = ConversationSnapshot(
                id: conversationID,
                title: nil,
                createdAt: now,
                lastActivityAt: now,
                state: .idle
            )
            $0.conversations.observe = { _, _ in
                AsyncStream { continuation in
                    continuation.yield(streamingSnapshot)
                    continuation.yield(idleSnapshot)
                    continuation.finish()
                }
            }
            $0.capabilityStoreDependency = .init(resolve: {
                @MainActor in
                let ttsParams = TTSParams(voiceID: "test-voice")
                let selection = RoleSelectionRecord(
                    capability: .tts,
                    instanceId: UUID(),
                    resourceID: ttsParams.voiceID ?? "",
                    paramsJSON: ttsParams.toData() ?? Data(),
                    updatedAt: now
                )
                let state = CapabilityStore.State(
                    entries: [.tts: .init(selection: selection)]
                )
                return Store(initialState: state) {
                    Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
                }
            })
        }
        store.exhaustivity = .off

        await store.send(.conversation(.setActiveConversation(conversationID)))
        await store.skipReceivedActions()
        XCTAssertEqual(store.state.wasStreaming, false)
        XCTAssertEqual(store.state.speech.playbackKey, PlaybackKey())
    }
}
