import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
import UIKit
import AVFoundation
#endif

@Reducer
struct ChatAudioFeature {
    @ObservableState
    struct State: Equatable {
        enum MicrophoneStatus: Equatable {
            case ok
            case disconnected
        }

        var sttSnapshot = SetupAggregator.Snapshot(channels: [:])
        var sessionState: SessionState?

        var recording = RecordingContext()
        var error: String?
        var microphoneStatus: MicrophoneStatus = .ok
        var microphoneStatusMessage: String?
        var isObserving = false
        var isPreparing = false
        var activeTranscriptionID: UUID?
        var pendingStartID: UUID?
        var activeConversationId: UUID?
        var languageCode: String? = AppSettingsFeature.defaultLanguageCode()
        var isSttSuppressedWhileTtsSpeaking = false
        var lastTranscriptMessage: String?
        var resumeRecordingAfterLifecycle = false

        struct RecordingContext: Equatable, Sendable {
            var intentID: UUID?
            var key: RecordingKey?

            var isRecording: Bool {
                return intentID != nil
            }
        }
    }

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
        case audioInputEvent(WhisperTranscriberClient.AudioInputEvent)
        case recordButtonTapped
        case stopTapped
        case stopCompleted
        case transcriptionEvent(TranscriptionEvent)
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

    @Dependency(\.setupAggregator) private var setupAggregator
    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    @Dependency(\.defaults) private var defaults
    @Dependency(\.storageClient) private var storageClient
    @Dependency(\.capabilityEvents) private var capabilityEvents
    @Dependency(\.uuid) private var uuid
    @Dependency(\.whisperTranscriber) private var whisperTranscriber
    private let logger = Logger(label: "Chat.AudioFeature")
    private let microphoneUnavailableMessage = "Microphone not available. Stop and start recording to retry."

    private enum CancelID: Hashable {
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
                    observeAppLifecycle(),
                    observeAudioInputEvents()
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
                return updateRecordingKeyIfNeeded(
                    &state,
                    allowRestart: state.hasSetupIssue == false
                )

            case let .sttSessionUpdated(sessionState):
                state.sessionState = sessionState
                return updateRecordingKeyIfNeeded(&state)

            case let .languageUpdated(language):
                state.languageCode = (language?.nonEmpty) ?? AppSettingsFeature.defaultLanguageCode()
                return updateRecordingKeyIfNeeded(&state)

            case let .audioInputEvent(event):
                switch event {
                case .available:
                    state.microphoneStatus = .ok
                    state.microphoneStatusMessage = nil
                case .unavailable:
                    state.microphoneStatus = .disconnected
                    state.microphoneStatusMessage = microphoneUnavailableMessage
                }
                return updateInputSuppression(
                    isSuppressedByTts: state.isSttSuppressedWhileTtsSpeaking,
                    microphoneStatus: state.microphoneStatus
                )

            case .recordButtonTapped:
                guard state.isPreparing == false else {
                    logger.debug(
                        "Ignoring record tap while preparing",
                        metadata: recordingMetadata(state: state, reason: "preparing")
                    )
                    return .none
                }
                guard state.recording.isRecording == false else { return .none }
                guard state.hasSetupIssue == false else {
                    state.error = state.setupIssueMessage ?? "Configure speech recognition in Setup."
                    return .none
                }
                guard let sessionState = state.sessionState else {
                    state.error = "Speech session unavailable."
                    return .none
                }
                guard sessionState.phase == .connected else {
                    state.error = "Speech session is not connected."
                    return .none
                }
                guard sessionState.provider?.kind == .whisper else {
                    state.error = "Unsupported STT provider."
                    return .none
                }
                state.error = nil
                state.isPreparing = true
                let intentID = uuid.next()
                let previousIntentID = state.recording.intentID
                state.recording.intentID = intentID
                state.recording.key = Self.makeRecordingKey(for: state)
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                state.pendingStartID = transcriptionID
                let language = state.languageCode?.nonEmpty
                return .merge(
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recording.intentID
                    ),
                    startRecording(
                    sessionState: sessionState,
                    transcriptionID: transcriptionID,
                    languageCode: language
                )
                )

            case .stopTapped:
                guard state.recording.isRecording else { return .none }
                let previousIntentID = state.recording.intentID
                state.recording.intentID = nil
                logger.info(
                    "Transcription stop tapped",
                    metadata: recordingMetadata(state: state, reason: "stopTapped")
                )
                state.error = nil
                state.isPreparing = true
                let transcriptionID = state.activeTranscriptionID ?? state.pendingStartID
                state.activeTranscriptionID = nil
                state.pendingStartID = nil
                clearRecordingIntent(&state)
                return .merge(
                    .cancel(id: CancelID.transcription),
                    endTranscription(transcriptionID),
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recording.intentID
                    )
                )

            case .stopCompleted:
                state.isPreparing = false
                return .none

            case .transcriptionEvent(.started):
                logger.debug("Transcription started")
                state.isPreparing = false
                state.pendingStartID = nil
                state.error = nil
                return .none

            case let .transcriptionEvent(.transcriptedSegments(snapshot)):
                logger.debug(
                    "Transcripts",
                    metadata: [
                        "transcriptCount": .string("\(snapshot.transcripts.count)"),
                    ]
                )
                state.error = nil
                let message = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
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
                let previousIntentID = state.recording.intentID
                state.activeTranscriptionID = nil
                state.pendingStartID = nil
                state.recording.intentID = nil
                state.isPreparing = false
                clearRecordingIntent(&state)
                return updateAudioSessionForIntentChange(
                    previousIntentID: previousIntentID,
                    currentIntentID: state.recording.intentID
                )

            case let .transcriptionEvent(.error(error)):
                logger.warning(
                    "Transcription error event",
                    metadata: recordingMetadata(state: state, reason: "error", error: error.message)
                )
                let modelCleanupEffect = cleanupMissingModelEffect(error, state: state)
                let previousIntentID = state.recording.intentID
                state.recording.intentID = nil
                state.error = error.message
                state.isPreparing = false
                state.activeTranscriptionID = nil
                state.pendingStartID = nil
                return .merge(
                    modelCleanupEffect,
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recording.intentID
                    )
                )

            case .transcriptionEvent:
                return .none

            case .appWillResignActive:
                guard state.recording.intentID == nil else { return .none }
                return stopRecordingForLifecycle(&state)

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
                    state.error = state.setupIssueMessage ?? "Configure speech recognition in Setup."
                    return .none
                }
                guard let sessionState = state.sessionState else {
                    state.error = "Speech session unavailable."
                    return .none
                }
                guard sessionState.phase == .connected else {
                    state.error = "Speech session is not connected."
                    return .none
                }
                guard sessionState.provider?.kind == .whisper else {
                    state.error = "Unsupported STT provider."
                    return .none
                }
                state.error = nil
                state.isPreparing = true
                let intentID = uuid.next()
                let previousIntentID = state.recording.intentID
                state.recording.intentID = intentID
                state.recording.key = Self.makeRecordingKey(for: state)
                guard let key = state.recording.key, key.intentID == intentID else {
                    state.isPreparing = false
                    state.recording.intentID = nil
                    return updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recording.intentID
                    )
                }
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                state.pendingStartID = transcriptionID
                let language = state.languageCode?.nonEmpty
                return .merge(
                    updateAudioSessionForIntentChange(
                        previousIntentID: previousIntentID,
                        currentIntentID: state.recording.intentID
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
                guard state.isSttSuppressedWhileTtsSpeaking == false else { return .none }
                state.isSttSuppressedWhileTtsSpeaking = true
                return updateInputSuppression(
                    isSuppressedByTts: state.isSttSuppressedWhileTtsSpeaking,
                    microphoneStatus: state.microphoneStatus
                )

            case .resumeForPlayback:
                guard state.isSttSuppressedWhileTtsSpeaking else { return .none }
                state.isSttSuppressedWhileTtsSpeaking = false
                return updateInputSuppression(
                    isSuppressedByTts: state.isSttSuppressedWhileTtsSpeaking,
                    microphoneStatus: state.microphoneStatus
                )

            }
        }
    }
}

private extension ChatAudioFeature {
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
        .run { [whisperTranscriber] send in
            let stream = await whisperTranscriber.audioInputEvents()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                await send(.audioInputEvent(event))
            }
        }
        .cancellable(id: CancelID.audioInputEvents, cancelInFlight: true)
    }

    func updateRecordingKeyIfNeeded(
        _ state: inout State,
        allowRestart: Bool = true
    ) -> Effect<Action> {
        let newKey = Self.makeRecordingKey(for: state)
        guard state.recording.key != newKey else { return .none }
        state.recording.key = newKey
        guard state.recording.key != nil else {
            return stopRecordingForInvalidState(&state)
        }
        guard allowRestart else { return .none }
        return restartTranscriptionForKeyChange(&state)
    }

    func restartTranscriptionForKeyChange(
        _ state: inout State
    ) -> Effect<Action> {
        guard state.recording.isRecording else { return .none }
        guard let sessionState = state.sessionState else {
            return stopRecordingForInvalidState(&state)
        }
        guard let _ = state.recording.key else {
            return stopRecordingForInvalidState(&state)
        }
        guard let currentTranscriptionID = state.activeTranscriptionID else {
            return .cancel(id: CancelID.transcription)
        }

        let newTranscriptionID = uuid.next()
        state.activeTranscriptionID = newTranscriptionID
        state.pendingStartID = newTranscriptionID
        state.error = nil
        state.isPreparing = true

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
                    capabilityStore().withState { $0.entry(for: .stt) }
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
            } catch let error as CapabilityError {
                logger.error("Transcription failed", metadata: ["error": "\(error)"])
                await send(.transcriptionEvent(.error(error)))
            } catch let error as ProviderError {
                logger.error("Transcription failed", metadata: ["error": "\(error)"])
                let capabilityError = CapabilityError(providerError: error)
                await send(.transcriptionEvent(.error(capabilityError)))
            } catch {
                logger.error("Failed to start audio recording", metadata: ["error": "\(error)"])
                let capabilityError = CapabilityError(
                    code: .unknown,
                    message: "Unable to start recording due to an unknown error.",
                    details: ["reason": String(describing: error)]
                )
                await send(.transcriptionEvent(.error(capabilityError)))
            }
        }
        .cancellable(id: CancelID.transcription, cancelInFlight: true)
    }

    func stopRecordingForInvalidState(
        _ state: inout State
    ) -> Effect<Action> {
        guard state.recording.isRecording else { return .none }
        let previousIntentID = state.recording.intentID
        logger.info(
            "Stopping recording due to invalid state",
            metadata: recordingMetadata(state: state, reason: "invalidState")
        )
        state.recording.intentID = nil
        state.error = nil
        state.isPreparing = false
        state.resumeRecordingAfterLifecycle = true
        let transcriptionID = state.activeTranscriptionID ?? state.pendingStartID
        state.activeTranscriptionID = nil
        state.pendingStartID = nil
        clearRecordingIntent(&state)
        return .merge(
            endTranscription(transcriptionID),
            updateAudioSessionForIntentChange(
                previousIntentID: previousIntentID,
                currentIntentID: state.recording.intentID
            )
        )
    }

    static func makeRecordingKey(
        for state: State
    ) -> RecordingKey? {
        guard let intentID = state.recording.intentID else { return nil }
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
        state.recording.intentID = nil
        state.recording.key = nil
    }

    func stopRecordingForLifecycle(_ state: inout State) -> Effect<Action> {
        guard state.recording.isRecording else { return .none }
        let previousIntentID = state.recording.intentID
        logger.info(
            "Stopping transcription due to app resigning active",
            metadata: recordingMetadata(state: state, reason: "lifecycle")
        )
        let transcriptionID = state.activeTranscriptionID
        state.resumeRecordingAfterLifecycle = true
        state.recording.intentID = nil
        state.error = nil
        state.isPreparing = false
        state.activeTranscriptionID = nil
        state.pendingStartID = nil
        clearRecordingIntent(&state)
        return .merge(
            .cancel(id: CancelID.transcription),
            endTranscription(transcriptionID),
            updateAudioSessionForIntentChange(
                previousIntentID: previousIntentID,
                currentIntentID: state.recording.intentID
            )
        )
    }

}

private extension ChatAudioFeature.State {

    var sttChannel: SetupAggregator.CapabilityChannels? {
        sttSnapshot.channels[.stt]
    }

    var hasSetupIssue: Bool {
        guard let channel = sttChannel else { return true }
        return channel.resource != .ok
    }

    var setupIssueMessage: String? {
        sttChannel?.issueMessage
    }
}

private extension ChatAudioFeature {
    func recordingMetadata(
        state: State,
        reason: String,
        error: String? = nil
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "reason": .string(reason),
            "intentId": .string(state.recording.intentID?.uuidString ?? "nil"),
            "activeConversationId": .string(state.activeConversationId?.uuidString ?? "nil"),
            "activeTranscriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil"),
            "sessionPhase": .string(String(describing: state.sessionState?.phase)),
            "providerKind": .string(state.sessionState?.provider?.kind.label ?? "nil"),
            "sttResource": .string(state.sttChannel?.resource.issueMessage ?? "ok"),
            "sttResourceId": .string(state.sttChannel?.resourceID ?? "nil"),
            "language": .string(state.languageCode?.nonEmpty ?? "nil"),
            "recordingKey": .string(state.recording.key == nil ? "nil" : "set")
        ]
        if let error {
            metadata["error"] = .string(error)
        }
        return metadata
    }
}

private extension ChatAudioFeature {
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
        isSuppressedByTts: Bool,
        microphoneStatus: State.MicrophoneStatus
    ) -> Effect<Action> {
        let shouldSuppress = isSuppressedByTts || microphoneStatus == .disconnected
        return .run { _ in
            if shouldSuppress == false {
                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    return
                }
            }
            guard Task.isCancelled == false else { return }
            AudioInputSuppression.shared.setSuppressed(shouldSuppress)
        }
        .cancellable(id: CancelID.inputSuppression, cancelInFlight: true)
    }

    func cleanupMissingModelEffect(
        _ error: CapabilityError,
        state: State
    ) -> Effect<Action> {
        guard error.code == .modelNotInstalled else { return .none }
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
}
