import ComposableArchitecture

extension ChatAudioFeature {
    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
            case .onAppear:
                guard state.isObserving == false else {
                    return .none
                }
                state.isObserving = true
                return .merge(
                    observeSetupSnapshot(),
                    observeSessionState(),
                    observeLanguage(),
                    observeAppLifecycle()
                )

            case .onDisappear:
                guard state.isObserving else { return .none }
                state.isObserving = false
                return .merge(
                    .cancel(id: CancelID.setupSnapshot),
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.language),
                    .cancel(id: CancelID.appLifecycle),
                    .cancel(id: CancelID.audioInputEvents)
                )

            case let .setupSnapshotUpdated(snapshot):
                state.sttSnapshot = snapshot
                logger.debug(
                    "STT setup snapshot updated",
                    metadata: recordingMetadata(state: state, reason: "setupSnapshotUpdated")
                )
                return updateRecordingKeyIfNeeded(
                    &state,
                    allowRestart: state.hasSetupIssue == false
                )

            case let .sttSessionUpdated(sessionState):
                state.sessionState = sessionState
                logger.debug(
                    "STT session updated",
                    metadata: recordingMetadata(state: state, reason: "sttSessionUpdated")
                )
                return updateRecordingKeyIfNeeded(&state)

            case let .languageUpdated(language):
                state.languageCode = (language?.nonEmpty) ?? AppSettingsFeature.defaultLanguageCode()
                logger.debug(
                    "STT language updated",
                    metadata: recordingMetadata(state: state, reason: "languageUpdated")
                )
                return updateRecordingKeyIfNeeded(&state)

            case let .audioInputEvent(event):
                switch event {
                case .available:
                    state.microphoneStatus = .ok
                    if state.pendingMicReconnect, state.recordingIntentID != nil {
                        state.pendingMicReconnect = false
                        guard state.hasSetupIssue == false else {
                            state.lifecycle = .failed(
                                message: state.setupIssueMessage ?? "Configure speech recognition in Setup."
                            )
                            return updateInputSuppression(isSuppressedByTts: state.isSuppressed)
                        }
                        guard let sessionState = state.sessionState else {
                            state.lifecycle = .failed(message: "Speech session unavailable.")
                            return updateInputSuppression(isSuppressedByTts: state.isSuppressed)
                        }
                        guard sessionState.phase == .connected else {
                            state.lifecycle = .failed(message: "Speech session is not connected.")
                            return updateInputSuppression(isSuppressedByTts: state.isSuppressed)
                        }
                        guard sessionState.provider?.kind == .whisper else {
                            state.lifecycle = .failed(message: "Unsupported STT provider.")
                            return updateInputSuppression(isSuppressedByTts: state.isSuppressed)
                        }
                        state.lifecycle = .starting
                        let previousTranscriptionID = state.activeTranscriptionID
                        let transcriptionID = uuid.next()
                        state.activeTranscriptionID = transcriptionID
                        state.pendingStartID = transcriptionID
                        return .merge(
                            prewarmTtsForAudioInteraction(),
                            updateInputSuppression(isSuppressedByTts: state.isSuppressed),
                            startRecording(
                                sessionState: sessionState,
                                transcriptionID: transcriptionID,
                                previousTranscriptionID: previousTranscriptionID,
                                languageCode: state.languageCode?.nonEmpty
                            )
                        )
                    }
                case .unavailable:
                    state.microphoneStatus = .disconnected(message: microphoneUnavailableMessage)
                    state.pendingMicReconnect = state.recordingIntentID != nil
                }
                return updateInputSuppression(isSuppressedByTts: state.isSuppressed)

            case .recordButtonTapped:
                logger.info(
                    "Record tap received",
                    metadata: recordingMetadata(state: state, reason: "recordButtonTapped")
                )
                guard state.isPreparing == false else {
                    logger.debug(
                        "Ignoring record tap while preparing",
                        metadata: recordingMetadata(state: state, reason: "preparing")
                    )
                    return .none
                }
                guard state.isRecording == false else { return .none }
                guard state.hasSetupIssue == false else {
                    logger.warning(
                        "Blocking record tap because speech setup is not ready",
                        metadata: recordingMetadata(
                            state: state,
                            reason: "setupIssue",
                            error: state.setupIssueMessage ?? "Configure speech recognition in Setup."
                        )
                    )
                    state.lifecycle = .failed(
                        message: state.setupIssueMessage ?? "Configure speech recognition in Setup."
                    )
                    return .none
                }
                guard let sessionState = state.sessionState else {
                    logger.warning(
                        "Blocking record tap because speech session is unavailable",
                        metadata: recordingMetadata(
                            state: state,
                            reason: "missingSession",
                            error: "Speech session unavailable."
                        )
                    )
                    state.lifecycle = .failed(message: "Speech session unavailable.")
                    return .none
                }
                guard sessionState.phase == .connected else {
                    logger.warning(
                        "Blocking record tap because speech session is not connected",
                        metadata: recordingMetadata(
                            state: state,
                            reason: "sessionNotConnected",
                            error: "Speech session is not connected."
                        )
                    )
                    state.lifecycle = .failed(message: "Speech session is not connected.")
                    return .none
                }
                guard sessionState.provider?.kind == .whisper else {
                    logger.warning(
                        "Blocking record tap because STT provider is unsupported",
                        metadata: recordingMetadata(
                            state: state,
                            reason: "unsupportedProvider",
                            error: "Unsupported STT provider."
                        )
                    )
                    state.lifecycle = .failed(message: "Unsupported STT provider.")
                    return .none
                }
                state.lifecycle = .starting
                state.pendingMicReconnect = false
                let intentID = uuid.next()
                let previousIntentID = state.recordingIntentID
                state.recordingIntentID = intentID
                state.recordingKey = Self.makeRecordingKey(for: state)
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                state.pendingStartID = transcriptionID
                let language = state.languageCode?.nonEmpty
                logger.info(
                    "Record tap accepted; starting transcription",
                    metadata: recordingMetadata(state: state, reason: "startingTranscription")
                )
                return .merge(
                    prewarmTtsForAudioInteraction(),
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recordingIntentID
                    ),
                    startRecording(
                    sessionState: sessionState,
                    transcriptionID: transcriptionID,
                    languageCode: language
                )
                )

            case .stopTapped:
                guard state.isRecording else { return .none }
                let previousIntentID = state.recordingIntentID
                state.recordingIntentID = nil
                state.pendingMicReconnect = false
                logger.info(
                    "Transcription stop tapped",
                    metadata: recordingMetadata(state: state, reason: "stopTapped")
                )
                state.lifecycle = .stopping
                let transcriptionID = state.activeTranscriptionID ?? state.pendingStartID
                state.activeTranscriptionID = nil
                state.pendingStartID = nil
                clearRecordingIntent(&state)
                return .merge(
                    .cancel(id: CancelID.transcription),
                    .cancel(id: CancelID.audioInputEvents),
                    endTranscription(transcriptionID),
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recordingIntentID
                    )
                )

            case .stopCompleted:
                state.lifecycle = .idle
                state.pendingMicReconnect = false
                return .none

            case .transcriptionEvent(.started):
                guard state.recordingIntentID != nil, state.pendingStartID != nil else {
                    return .none
                }
                logger.debug("Transcription started")
                state.lifecycle = .recording
                state.pendingStartID = nil
                // Invariant: mic availability monitoring starts only after recording begins.
                return observeAudioInputEvents()

            case let .transcriptionEvent(.transcriptedSegments(snapshot)):
                logger.debug(
                    "Transcripts",
                    metadata: [
                        "transcriptCount": .string("\(snapshot.transcripts.count)"),
                    ]
                )
                let rawMessage = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard rawMessage.isEmpty == false else {
                    return .none
                }
                let message = TranscriptFilter
                    .redactedText(rawMessage)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard message.isEmpty == false else {
                    return .none
                }
                guard TranscriptFilter.shouldDrop(message) == false else {
                    logger.info(
                        "Transcript dropped by filter",
                        metadata: [
                            "length": .string("\(message.count)"),
                            "preview": .string(String(message.prefix(48)))
                        ]
                    )
                    return .none
                }
                state.lastTranscriptMessage = message
                return .send(.delegate(.sendMessage(message)))

            case .transcriptionEvent(.finished):
                logger.info(
                    "Transcription finished event",
                    metadata: recordingMetadata(state: state, reason: "finished")
                )
                let previousIntentID = state.recordingIntentID
                state.activeTranscriptionID = nil
                state.pendingStartID = nil
                state.recordingIntentID = nil
                state.pendingMicReconnect = false
                state.lifecycle = .idle
                clearRecordingIntent(&state)
                return .merge(
                    .cancel(id: CancelID.audioInputEvents),
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recordingIntentID
                    )
                )

            case let .transcriptionEvent(.error(error)):
                logger.warning(
                    "Transcription error event",
                    metadata: recordingMetadata(state: state, reason: "error", error: error.userFacingMessage)
                )
                let modelCleanupEffect = cleanupMissingModelEffect(error, state: state)
                let microphonePermissionAlertEffect = microphonePermissionAlertEffect(error)
                let previousIntentID = state.recordingIntentID
                state.recordingIntentID = nil
                state.lifecycle = .failed(message: error.userFacingMessage)
                state.activeTranscriptionID = nil
                state.pendingStartID = nil
                state.pendingMicReconnect = false
                return .merge(
                    .cancel(id: CancelID.audioInputEvents),
                    modelCleanupEffect,
                    microphonePermissionAlertEffect,
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recordingIntentID
                    )
                )

            case .transcriptionEvent:
                return .none

            case .dismissError:
                if case .failed = state.lifecycle {
                    state.lifecycle = .idle
                }
                return .none

            case .appWillResignActive:
                return .none

            case .appDidBecomeActive:
                guard state.resumeRecordingAfterLifecycle else { return .none }
                guard state.isPreparing == false else {
                    logger.debug(
                        "Skipping auto-resume while preparing",
                        metadata: recordingMetadata(state: state, reason: "preparing")
                    )
                    return .none
                }
                state.resumeRecordingAfterLifecycle = false
                guard state.hasSetupIssue == false else {
                    state.lifecycle = .failed(
                        message: state.setupIssueMessage ?? "Configure speech recognition in Setup."
                    )
                    return .none
                }
                guard let sessionState = state.sessionState else {
                    state.lifecycle = .failed(message: "Speech session unavailable.")
                    return .none
                }
                guard sessionState.phase == .connected else {
                    state.lifecycle = .failed(message: "Speech session is not connected.")
                    return .none
                }
                guard sessionState.provider?.kind == .whisper else {
                    state.lifecycle = .failed(message: "Unsupported STT provider.")
                    return .none
                }
                state.lifecycle = .starting
                let intentID = uuid.next()
                let previousIntentID = state.recordingIntentID
                state.recordingIntentID = intentID
                state.recordingKey = Self.makeRecordingKey(for: state)
                guard let key = state.recordingKey, key.intentID == intentID else {
                    state.lifecycle = .idle
                    state.recordingIntentID = nil
                    return updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recordingIntentID
                    )
                }
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                state.pendingStartID = transcriptionID
                let language = state.languageCode?.nonEmpty
                return .merge(
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recordingIntentID
                    ),
                    startRecording(
                        sessionState: sessionState,
                        transcriptionID: transcriptionID,
                        languageCode: language
                    )
                )

            case let .delegate(.sendMessage(message)):
                logger.info("Forwarding transcript", metadata: ["length": "\(message.count)"])
                return .none

            case let .activeConversationChanged(conversationID):
                state.activeConversationId = conversationID
                state.lastTranscriptMessage = nil
                return updateRecordingKeyIfNeeded(&state)

            case .pauseForPlayback:
                guard state.isSuppressed == false else { return .none }
                state.isSuppressed = true
                return updateInputSuppression(isSuppressedByTts: state.isSuppressed)

            case .resumeForPlayback:
                guard state.isSuppressed else { return .none }
                state.isSuppressed = false
                return updateInputSuppression(isSuppressedByTts: state.isSuppressed)

        }
    }
}
