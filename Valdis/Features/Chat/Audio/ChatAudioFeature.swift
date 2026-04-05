import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatAudioFeature {
    let runtimeOwnership: ChatAudioRuntime.Ownership

    init(runtimeOwnership: ChatAudioRuntime.Ownership = .init()) {
        self.runtimeOwnership = runtimeOwnership
    }

    enum DelegateAction: Equatable {
        case sendMessage(String)
    }

    struct RuntimeViewState: Equatable, Sendable {
        var hasActiveRecording: Bool
        var microphoneStatus: State.MicrophoneStatus
        var lifecycle: State.Lifecycle
    }

    struct RuntimeSeedState: Equatable, Sendable {
        var viewState: RuntimeViewState
        var activeConversationID: UUID?
        var isSuppressed: Bool
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case recordButtonTapped
        case stopTapped
        case runtimeViewStateUpdated(RuntimeViewState)
        case runtimeTranscriptReady(String)
        case runtimeRecordingError(AppError, modelID: String?)
        case dismissError
        case delegate(DelegateAction)
        case activeConversationChanged(UUID?)
        case pauseForPlayback
        case resumeForPlayback
    }

    @Dependency(\.setupAggregator) var setupAggregator
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.defaults) var defaults
    @Dependency(\.storageClient) var storageClient
    @Dependency(\.capabilityEvents) var capabilityEvents
    @Dependency(\.audioInputAvailability) var audioInputAvailability
    @Dependency(\.alertClient) var alertClient
    let logger = Logger(label: "Chat.AudioFeature")
    let microphoneUnavailableMessage = "Microphone not available. Please enable a microphone."

    enum CancelID: Hashable {
        case observation
        case startRecording
        case inputSuppression
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            reduce(into: &state, action: action)
        }
    }
}
