import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatAudioFeature {
    enum DelegateAction: Equatable {
        case sendMessage(String)
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case setupSnapshotUpdated(SetupAggregator.Snapshot)
        case sttSessionUpdated(SessionState)
        case languageUpdated(String?)
        case audioInputEvent(AudioInputAvailability)
        case recordButtonTapped
        case stopTapped
        case stopCompleted
        case transcriptionEvent(TranscriptionEvent)
        case dismissError
        case appWillResignActive
        case appDidBecomeActive
        case delegate(DelegateAction)
        case activeConversationChanged(UUID?)
        case pauseForPlayback
        case resumeForPlayback
    }

    struct RecordingKey: Equatable, Sendable {
        var intentID: UUID
        var sttChannel: SetupAggregator.CapabilityChannels?
        var languageCode: String?
        var conversationID: UUID?
    }

    @Dependency(\.setupAggregator) var setupAggregator
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.capabilityStoreDependency) var capabilityStore
    @Dependency(\.defaults) var defaults
    @Dependency(\.storageClient) var storageClient
    @Dependency(\.capabilityEvents) var capabilityEvents
    @Dependency(\.uuid) var uuid
    @Dependency(\.audioInputAvailability) var audioInputAvailability
    @Dependency(\.alertClient) var alertClient
    let logger = Logger(label: "Chat.AudioFeature")
    let microphoneUnavailableMessage = "Microphone not available. Please enable a microphone."

    enum CancelID: Hashable {
        case setupSnapshot
        case session
        case transcription
        case language
        case appLifecycle
        case audioInputEvents
        case inputSuppression
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            reduce(into: &state, action: action)
        }
    }
}
