import ComposableArchitecture
import Foundation

@testable import Valdis

@MainActor
func makeChatRootFeatureTestStore(
    initialState: ChatRootFeature.State
) -> TestStore<ChatRootFeature.State, ChatRootFeature.Action> {
    let ttsProviderID = UUID(uuidString: "00000000-0000-0000-0000-000000007750")!
    let ttsProvider = ProviderSnapshot(
        id: ttsProviderID,
        capability: .tts,
        kind: .apple,
        label: "Apple TTS",
        baseURL: ""
    )
    let ttsSelection = RoleSelectionRecord(
        capability: .tts,
        instanceId: ttsProviderID,
        resourceID: "ava",
        paramsJSON: TTSParams(voiceID: "ava").toData() ?? Data(),
        updatedAt: Date(timeIntervalSince1970: 0)
    )
    let ttsEntry = CapabilityStore.State.Entry(
        selection: ttsSelection,
        provider: ttsProvider,
        providers: [ttsProvider]
    )

    return TestStore(initialState: initialState) {
        ChatRootFeature()
    } withDependencies: {
        $0.date = DateGenerator { Date(timeIntervalSince1970: 0) }
        $0.chatSettings = .testValue
        $0.historyPipeline = .unimplemented
        $0.capabilityStoreDependency = .mock(entries: [.tts: ttsEntry])
        $0.capabilitySessions = .noop
        $0.messages = .testValue
        $0.storageClient = StorageClient(
            attachments: StorageAttachmentsClient(
                snapshot: { _ in nil },
                snapshots: { _ in [] },
                upsert: { _ in },
                delete: { _ in },
                deleteMany: { _ in }
            )
        )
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
