import ComposableArchitecture

extension ChatAudioFeature {
    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .onAppear:
            return observeFeatureRuntime(state)

        case .onDisappear:
            return handleFeatureDisappear(&state)

        case let .runtimeViewStateUpdated(runtimeState):
            state.hasActiveRecording = runtimeState.hasActiveRecording
            state.microphoneStatus = runtimeState.microphoneStatus
            state.lifecycle = runtimeState.lifecycle
            return .none

        case .recordButtonTapped:
            return handleRecordButtonTap(&state)

        case .stopTapped:
            return handleStopTapped(&state)

        case let .runtimeTranscriptReady(message):
            logger.debug("Transcript ready", metadata: ["length": "\(message.count)"])
            state.lastTranscriptMessage = message
            return .send(.delegate(.sendMessage(message)))

        case let .runtimeRecordingError(error, modelID):
            return handleTranscriptionFailure(&state, error: error, modelID: modelID)

        case .dismissError:
            return runtime().handleDismissError()

        case let .delegate(.sendMessage(message)):
            logger.info("Forwarding transcript", metadata: ["length": "\(message.count)"])
            return .none

        case let .activeConversationChanged(conversationID):
            state.lastTranscriptMessage = nil
            state.activeConversationID = conversationID
            return runtime().handleActiveConversationChanged(conversationID)

        case .pauseForPlayback:
            state.isSuppressed = true
            return runtime().handlePauseForPlayback()

        case .resumeForPlayback:
            state.isSuppressed = false
            return runtime().handleResumeForPlayback()
        }
    }
}
