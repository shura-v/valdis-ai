import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
import UIKit
import AVFoundation
#endif

extension ChatAudioFeature {
    func observeSetupSnapshot() -> Effect<Action> {
        .run { [setupAggregator] send in
            let stream = await setupAggregator.subscribe()
            for await snapshot in stream {
                guard Task.isCancelled == false else { break }
                await send(.setupSnapshotUpdated(snapshot))
            }
        }
        .cancellable(id: CancelID.setupSnapshot, cancelInFlight: true)
    }

    func observeSessionState() -> Effect<Action> {
        .run { [capabilitySessions] send in
            let stream = capabilitySessions.observe(.stt, replayCurrent: true)
            for await session in stream {
                guard Task.isCancelled == false else { break }
                await send(.sttSessionUpdated(session))
            }
        }
        .cancellable(id: CancelID.session, cancelInFlight: true)
    }

    func observeLanguage() -> Effect<Action> {
        .run { [defaults] send in
            let stream = defaults.observeString(.languageCode)
            for await value in stream {
                guard Task.isCancelled == false else { break }
                await send(.languageUpdated(value))
            }
        }
        .cancellable(id: CancelID.language, cancelInFlight: true)
    }

    func observeAppLifecycle() -> Effect<Action> {
        #if os(iOS)
            .run { send in
                let center = NotificationCenter.default
                let resignSequence = center.notifications(
                    named: UIApplication.willResignActiveNotification
                )
                let activeSequence = center.notifications(
                    named: UIApplication.didBecomeActiveNotification
                )
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await _ in resignSequence {
                            guard Task.isCancelled == false else { break }
                            await send(.appWillResignActive)
                        }
                    }
                    group.addTask {
                        for await _ in activeSequence {
                            guard Task.isCancelled == false else { break }
                            await send(.appDidBecomeActive)
                        }
                    }
                    await group.waitForAll()
                }
            }
            .cancellable(id: CancelID.appLifecycle, cancelInFlight: true)
        #else
            return .none
        #endif
    }

    func observeAudioInputEvents() -> Effect<Action> {
        .run { [audioInputAvailability] send in
            let stream = audioInputAvailability.observe()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                await send(.audioInputEvent(event))
            }
        }
        .cancellable(id: CancelID.audioInputEvents, cancelInFlight: true)
    }

    func prewarmTtsForAudioInteraction() -> Effect<Action> {
        .run { [capabilitySessions] _ in
            await capabilitySessions.prewarmTtsForAudioInteraction()
        }
    }

    func updateRecordingKeyIfNeeded(
        _ state: inout State,
        allowRestart: Bool = true
    ) -> Effect<Action> {
        let newKey = Self.makeRecordingKey(for: state)
        guard state.recordingKey != newKey else { return .none }
        logger.info(
            "STT recording key changed",
            metadata: recordingKeyMetadata(
                old: state.recordingKey,
                new: newKey,
                state: state,
                allowRestart: allowRestart
            )
        )
        state.recordingKey = newKey
        guard state.recordingKey != nil else {
            return stopRecordingForInvalidState(&state)
        }
        guard allowRestart else { return .none }
        return restartTranscriptionForKeyChange(&state)
    }

    func restartTranscriptionForKeyChange(
        _ state: inout State
    ) -> Effect<Action> {
        guard state.isRecording else { return .none }
        guard let sessionState = state.sessionState else {
            return stopRecordingForInvalidState(&state)
        }
        guard let _ = state.recordingKey else {
            return stopRecordingForInvalidState(&state)
        }
        guard let currentTranscriptionID = state.activeTranscriptionID else {
            return .cancel(id: CancelID.transcription)
        }

        let newTranscriptionID = uuid.next()
        state.activeTranscriptionID = newTranscriptionID
        state.pendingStartID = newTranscriptionID
        state.lifecycle = .starting

        return .merge(
            .cancel(id: CancelID.transcription),
            startRecording(
                sessionState: sessionState,
                transcriptionID: newTranscriptionID,
                previousTranscriptionID: currentTranscriptionID,
                languageCode: state.languageCode?.nonEmpty
            )
        )
    }

    func endTranscription(_ transcriptionID: UUID?) -> Effect<Action> {
        guard let transcriptionID else { return .send(.stopCompleted) }
        return .concatenate(
            .run { [capabilitySessions, logger] _ in
                do {
                    try await capabilitySessions.withSttSession { session, _ in
                        try await session.endTranscribe(transcriptionID: transcriptionID)
                    }
                } catch {
                logger.debug(
                    "Failed to end transcription",
                    metadata: [
                        "transcriptionId": .string(transcriptionID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                    )
                }
            },
            .send(.stopCompleted)
        )
    }

    func endTranscriptionSilently(_ transcriptionID: UUID?) -> Effect<Action> {
        guard let transcriptionID else { return .none }
        return .run { [capabilitySessions, logger] _ in
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    try await session.endTranscribe(transcriptionID: transcriptionID)
                }
            } catch {
                logger.debug(
                    "Failed to end transcription",
                    metadata: [
                        "transcriptionId": .string(transcriptionID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }

    func pauseTranscription(_ transcriptionID: UUID) -> Effect<Action> {
        .run { [capabilitySessions, logger] _ in
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    try await session.pauseTranscribe(transcriptionID: transcriptionID)
                }
            } catch {
                logger.debug(
                    "Failed to pause transcription",
                    metadata: [
                        "transcriptionId": .string(transcriptionID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }

    func resumeTranscription(_ transcriptionID: UUID) -> Effect<Action> {
        .run { [capabilitySessions, logger] _ in
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    try await session.resumeTranscribe(transcriptionID: transcriptionID)
                }
            } catch {
                logger.debug(
                    "Failed to resume transcription",
                    metadata: [
                        "transcriptionId": .string(transcriptionID.uuidString),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }

    func startRecording(
        sessionState: SessionState,
        transcriptionID: UUID,
        previousTranscriptionID: UUID? = nil,
        languageCode: String?
    ) -> Effect<Action> {
        return .run { [capabilityStore, capabilitySessions, logger, languageCode] send in
            do {
                let sttEntry = await MainActor.run {
                    capabilityStore().state.entry(for: .stt)
                }

                guard let resolvedModelID = sttEntry.selection?.resourceID.nonEmpty else {
                    throw RecordingPreparationError.missingModelSelection
                }

                let params = STTParams()

                logger.debug(
                    "Starting STT transcription",
                    metadata: [
                        "modelID": .string(resolvedModelID),
                        "language": .string(languageCode ?? "nil")
                    ]
                )
                logger.info(
                    "Opening STT session for transcription",
                    metadata: [
                        "transcriptionId": .string(transcriptionID.uuidString),
                        "modelID": .string(resolvedModelID),
                        "language": .string(languageCode ?? "nil")
                    ]
                )

                try await capabilitySessions.withSttSession { session, _ in
                    if let previousTranscriptionID {
                        do {
                            try await session.endTranscribe(transcriptionID: previousTranscriptionID)
                        } catch {
                            logger.debug(
                                "Failed to end previous transcription before restart",
                                metadata: [
                                    "transcriptionId": .string(previousTranscriptionID.uuidString),
                                    "error": .string(String(describing: error))
                                ]
                            )
                        }
                    }

                    try await session.startTranscribe(
                        SttTranscriptionRequest(
                            transcriptionID: transcriptionID,
                            modelID: resolvedModelID,
                            params: params,
                            languageCode: languageCode.nonEmpty
                        )
                    )
                    let events = await session.events()
                    for await event in events {
                        guard Task.isCancelled == false else { break }
                        guard case let .transcription(payload) = event,
                              payload.transcriptionID == transcriptionID
                        else {
                            continue
                        }
                        await send(.transcriptionEvent(payload.event))
                        if case .finished = payload.event {
                            break
                        }
                    }
                }
            } catch is CancellationError {
                logger.info("Cancelled audio recording")
                let cancelledTranscriptionID = transcriptionID
                Task<Void, Never>.detached { [capabilitySessions, logger] in
                    do {
                        try await capabilitySessions.withSttSession { session, _ in
                            try await session.endTranscribe(transcriptionID: cancelledTranscriptionID)
                        }
                    } catch {
                        logger.debug(
                            "Failed to end transcription after cancellation",
                            metadata: [
                                "transcriptionId": .string(cancelledTranscriptionID.uuidString),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                }
            } catch let appError as AppError {
                logger.error("Transcription failed", metadata: ["error": "\(appError)"])
                await send(.transcriptionEvent(.error(appError)))
            } catch {
                let appError = AppError.from(error)
                logger.error("Failed to start audio recording", metadata: ["error": "\(appError)"])
                await send(.transcriptionEvent(.error(appError)))
            }
        }
        .cancellable(id: CancelID.transcription, cancelInFlight: true)
    }

    func stopRecordingForInvalidState(
        _ state: inout State
    ) -> Effect<Action> {
        guard state.isRecording else { return .none }
        let previousIntentID = state.recordingIntentID
        logger.info(
            "Stopping recording due to invalid state",
            metadata: recordingMetadata(state: state, reason: "invalidState")
        )
        state.recordingIntentID = nil
        state.pendingMicReconnect = false
        state.lifecycle = .stopping
        state.resumeRecordingAfterLifecycle = true
        let transcriptionID = state.activeTranscriptionID ?? state.pendingStartID
        state.activeTranscriptionID = nil
        state.pendingStartID = nil
        clearRecordingIntent(&state)
        return .merge(
            .cancel(id: CancelID.audioInputEvents),
            endTranscription(transcriptionID),
            updateAudioSessionForIntentChange(
                previousIntentID: previousIntentID,
                currentIntentID: state.recordingIntentID
            )
        )
    }

    static func makeRecordingKey(
        for state: State
    ) -> RecordingKey? {
        guard let intentID = state.recordingIntentID else { return nil }
        guard state.hasSetupIssue == false else { return nil }
        guard
            let sessionState = state.sessionState,
            sessionState.phase == .connected,
            sessionState.provider?.kind == .whisper
        else {
            return nil
        }
        return RecordingKey(
            intentID: intentID,
            sttChannel: state.sttChannel,
            languageCode: state.languageCode?.nonEmpty,
            conversationID: state.activeConversationId
        )
    }

    func clearRecordingIntent(_ state: inout State) {
        state.recordingIntentID = nil
        state.recordingKey = nil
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
            "intentId": .string(state.recordingIntentID?.uuidString ?? "nil"),
            "activeConversationId": .string(state.activeConversationId?.uuidString ?? "nil"),
            "activeTranscriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil"),
            "sessionPhase": .string(String(describing: state.sessionState?.phase)),
            "providerKind": .string(state.sessionState?.provider?.kind.label ?? "nil"),
            "sttResource": .string(state.sttChannel?.resource.issueMessage ?? "ok"),
            "sttResourceId": .string(state.sttChannel?.resourceID ?? "nil"),
            "ttsResource": .string(state.ttsChannel?.resource.issueMessage ?? "ok"),
            "ttsResourceId": .string(state.ttsChannel?.resourceID ?? "nil"),
            "language": .string(state.languageCode?.nonEmpty ?? "nil"),
            "recordingKey": .string(state.recordingKey == nil ? "nil" : "set")
        ]
        if let error {
            metadata["error"] = .string(error)
        }
        return metadata
    }

    func recordingKeyMetadata(
        old: RecordingKey?,
        new: RecordingKey?,
        state: State,
        allowRestart: Bool
    ) -> Logger.Metadata {
        var metadata = recordingMetadata(state: state, reason: "recordingKeyChanged")
        metadata["allowRestart"] = .string(allowRestart ? "true" : "false")
        metadata["oldKeyIntentId"] = .string(old?.intentID.uuidString ?? "nil")
        metadata["newKeyIntentId"] = .string(new?.intentID.uuidString ?? "nil")
        metadata["oldKeyResourceId"] = .string(old?.sttChannel?.resourceID ?? "nil")
        metadata["newKeyResourceId"] = .string(new?.sttChannel?.resourceID ?? "nil")
        metadata["oldKeyLanguage"] = .string(old?.languageCode?.nonEmpty ?? "nil")
        metadata["newKeyLanguage"] = .string(new?.languageCode?.nonEmpty ?? "nil")
        metadata["oldKeyConversationId"] = .string(old?.conversationID?.uuidString ?? "nil")
        metadata["newKeyConversationId"] = .string(new?.conversationID?.uuidString ?? "nil")
        return metadata
    }
}

extension ChatAudioFeature {
    enum RecordingPreparationError: Error {
        case missingModelSelection
    }

    func updateAudioSessionForIntentChange(
        previousIntentID: UUID?,
        currentIntentID: UUID?
    ) -> Effect<Action> {
        #if os(iOS)
            guard (previousIntentID == nil) != (currentIntentID == nil) else { return .none }
            let shouldActivate = currentIntentID != nil
            return .run { [logger] _ in
                await MainActor.run {
                    let session = AVAudioSession.sharedInstance()
                    do {
                        if shouldActivate {
                            try session.setCategory(
                                .playAndRecord,
                                mode: .voiceChat,
                                options: [
                                    .defaultToSpeaker,
                                    .allowBluetoothHFP,
                                    .allowBluetoothA2DP,
                                    .duckOthers
                                ]
                            )
                            try session.setActive(true, options: .notifyOthersOnDeactivation)
                            logger.info(
                                "Audio session activated",
                                metadata: ["reason": .string("intentID")]
                            )
                        } else {
                            try session.setActive(false, options: .notifyOthersOnDeactivation)
                            logger.info(
                                "Audio session deactivated",
                                metadata: ["reason": .string("intentID")]
                            )
                        }
                    } catch {
                        logger.error(
                            "Audio session update failed",
                            metadata: [
                                "reason": .string("intentID"),
                                "error": .string(String(describing: error))
                            ]
                        )
                    }
                }
            }
        #else
            .none
        #endif
    }

    func updateInputSuppression(
        isSuppressedByTts: Bool
    ) -> Effect<Action> {
        let shouldSuppress = isSuppressedByTts
        return .run { [capabilitySessions, logger] _ in
            if shouldSuppress == false {
                do {
                try await Task.sleep(nanoseconds: 200_000_000)
                } catch {
                    return
                }
            }
            guard Task.isCancelled == false else { return }
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    await session.setInputSuppressed(shouldSuppress)
                }
            } catch {
                logger.debug(
                    "Input suppression skipped",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
        .cancellable(id: CancelID.inputSuppression, cancelInFlight: true)
    }

    func cleanupMissingModelEffect(
        _ error: AppError,
        state: State
    ) -> Effect<Action> {
        guard error.code == .stt(.modelNotInstalled) else { return .none }
        guard let modelID = state.sttChannel?.resourceID, modelID.isEmpty == false else {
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
