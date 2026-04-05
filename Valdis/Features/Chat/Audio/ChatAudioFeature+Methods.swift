import ComposableArchitecture
import Foundation
import Logging

extension ChatAudioFeature {
    func runtime() -> ChatAudioRuntime {
        ChatAudioRuntime(
            audioInputAvailability: audioInputAvailability,
            capabilitySessions: capabilitySessions,
            defaults: defaults,
            logger: logger,
            ownership: runtimeOwnership,
            setupAggregator: setupAggregator
        )
    }

    func observeFeatureRuntime(_ state: State) -> Effect<Action> {
        runtime().observeFeatureRuntime(
            seedState: .init(
                viewState: .init(
                    hasActiveRecording: state.hasActiveRecording,
                    microphoneStatus: state.microphoneStatus,
                    lifecycle: state.lifecycle
                ),
                activeConversationID: state.activeConversationID,
                isSuppressed: state.isSuppressed
            )
        )
    }

    func handleFeatureDisappear(_ state: inout State) -> Effect<Action> {
        runtime().handleFeatureDisappear()
    }

    func handleRecordButtonTap(_ state: inout State) -> Effect<Action> {
        logger.info(
            "Record tap received",
            metadata: recordingMetadata(state: state, reason: "recordButtonTapped")
        )
        return runtime().handleRecordIntent()
    }

    func handleStopTapped(_ state: inout State) -> Effect<Action> {
        logger.info(
            "Transcription stop tapped",
            metadata: recordingMetadata(state: state, reason: "stopTapped")
        )
        return runtime().handleStopIntent()
    }

    func handleTranscriptionFailure(
        _ state: inout State,
        error: AppError,
        modelID: String?
    ) -> Effect<Action> {
        logger.warning(
            "Transcription error event",
            metadata: recordingMetadata(state: state, reason: "error", error: error.userFacingMessage)
        )
        let modelCleanupEffect = cleanupMissingModelEffect(error, modelID: modelID)
        let microphonePermissionAlertEffect = microphonePermissionAlertEffect(error)
        return .merge(modelCleanupEffect, microphonePermissionAlertEffect)
    }

}

extension ChatAudioFeature {
    func recordingMetadata(
        state: State,
        reason: String,
        error: String? = nil
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "reason": .string(reason),
            "hasActiveRecording": .string(state.hasActiveRecording ? "true" : "false"),
            "lifecycle": .string(String(describing: state.lifecycle)),
            "microphoneStatus": .string(String(describing: state.microphoneStatus))
        ]
        if let error {
            metadata["error"] = .string(error)
        }
        return metadata
    }

}

extension ChatAudioFeature {
    func cleanupMissingModelEffect(
        _ error: AppError,
        modelID: String?
    ) -> Effect<Action> {
        guard error.code == .stt(.modelNotInstalled) else { return .none }
        guard let modelID, modelID.isEmpty == false else {
            return .none
        }
        return .run { [storageClient, capabilityEvents] _ in
            let deleted = await storageClient.installables.delete(
                .init(capability: .stt, kind: .whisper, resourceID: modelID)
            )
            guard deleted else { return }
            capabilityEvents.emit(.installableUpdated(.stt))
        }
    }

    func microphonePermissionAlertEffect(_ error: AppError) -> Effect<Action> {
        guard error.code == .stt(.microphonePermissionDenied) else { return .none }
        return .run { [alertClient] _ in
            await alertClient.present(
                AlertDescriptor(
                    title: "Microphone Access Needed",
                    message: "Microphone access is required for transcription. Open System Settings to allow microphone access.",
                    dismissTitle: "Cancel",
                    primaryAction: .init(
                        title: "Open Settings",
                        intent: .openMicrophoneSettings
                    )
                )
            )
        }
    }
}
