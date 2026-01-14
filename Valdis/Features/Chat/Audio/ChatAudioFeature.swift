import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
import UIKit
#endif

@Reducer
struct ChatAudioFeature {
    @ObservableState
    struct State: Equatable {
        var sttSnapshot = SetupAggregator.Snapshot(channels: [:])
        var sessionState: SessionState?

        var previewText = ""
        var recording = RecordingContext()
        var error: String?
        var isObserving = false
        var isPreparing = false
        var activeTranscriptionID: UUID?
        var activeConversationId: UUID?
        var languageCode: String? = AppSettingsFeature.defaultLanguageCode()
        var isPausedForPlayback = false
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
        case autoSubmitTimerFired(UUID)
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
    @Dependency(\.continuousClock) private var clock
    private let logger = Logger(label: "Chat.AudioFeature")

    private enum CancelID: Hashable {
        case setupSnapshot
        case session
        case transcription
        case language
        case autoSubmit
        case appLifecycle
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
                    observeAppLifecycle()
                )

            case .onDisappear:
                guard state.isObserving else { return .none }
                state.isObserving = false
                state.recording.intentID = nil
                state.previewText = ""
                state.error = nil
                state.isPreparing = false
                state.isPausedForPlayback = false
                state.resumeRecordingAfterLifecycle = false
                clearRecordingIntent(&state)
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                return .merge(
                    .cancel(id: CancelID.setupSnapshot),
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.language),
                    .cancel(id: CancelID.transcription),
                    .cancel(id: CancelID.autoSubmit),
                    .cancel(id: CancelID.appLifecycle),
                    teardownTranscriptionOnDisappear(transcriptionID: transcriptionID)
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

            case .recordButtonTapped:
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
                state.previewText = ""
                state.isPreparing = true
                let intentID = uuid.next()
                state.recording.intentID = intentID
                state.recording.key = Self.makeRecordingKey(for: state)
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                let language = state.languageCode?.nonEmpty
                return startRecording(
                    sessionState: sessionState,
                    transcriptionID: transcriptionID,
                    languageCode: language
                )

            case .stopTapped:
                guard state.recording.isRecording else { return .none }
                state.recording.intentID = nil
                logger.info(
                    "Transcription stop tapped",
                    metadata: ["transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil")]
                )
                state.error = nil
                state.isPreparing = true
                state.isPausedForPlayback = false
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                clearRecordingIntent(&state)
                state.previewText = ""
                return .merge(
                    .cancel(id: CancelID.autoSubmit),
                    endTranscription(transcriptionID)
                )

            case .stopCompleted:
                state.isPreparing = false
                return .none

            case .transcriptionEvent(.started):
                logger.debug("Transcription started")
                state.isPreparing = false
                state.error = nil
                return resetAutoSubmitTimer(state)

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
                if state.lastTranscriptMessage == message {
                    return resetAutoSubmitTimer(state)
                }
                state.lastTranscriptMessage = message
                state.previewText = message
                return .merge(
                    .send(.delegate(.sendMessage(message))),
                    resetAutoSubmitTimer(state)
                )

            case .transcriptionEvent(.finished):
                logger.info(
                    "Transcription finished event",
                    metadata: ["transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil")]
                )
                state.previewText = ""
                state.activeTranscriptionID = nil
                state.recording.intentID = nil
                state.isPreparing = false
                clearRecordingIntent(&state)
                return .cancel(id: CancelID.autoSubmit)

            case let .transcriptionEvent(.error(error)):
                logger.warning(
                    "Transcription error event",
                    metadata: [
                        "transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil"),
                        "reason": .string(error.message)
                    ]
                )
                let modelCleanupEffect = cleanupMissingModelEffect(error, state: state)
                state.recording.intentID = nil
                state.error = error.message
                state.isPreparing = false
                state.activeTranscriptionID = nil
                state.previewText = ""
                state.isPausedForPlayback = false
                return .merge(
                    .cancel(id: CancelID.autoSubmit),
                    modelCleanupEffect
                )

            case .transcriptionEvent:
                return .none

            case .appWillResignActive:
                return stopRecordingForLifecycle(&state)

            case .appDidBecomeActive:
                guard state.resumeRecordingAfterLifecycle else { return .none }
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
                state.previewText = ""
                state.isPreparing = true
                state.isPausedForPlayback = false
                let intentID = uuid.next()
                state.recording.intentID = intentID
                state.recording.key = Self.makeRecordingKey(for: state)
                guard let key = state.recording.key, key.intentID == intentID else {
                    state.isPreparing = false
                    state.recording.intentID = nil
                    return .none
                }
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                let language = state.languageCode?.nonEmpty
                return startRecording(
                    sessionState: sessionState,
                    transcriptionID: transcriptionID,
                    languageCode: language
                )

            case let .delegate(.sendMessage(message)):
                logger.info("Forwarding transcript", metadata: ["length": "\(message.count)"])
                return .none

            case let .activeConversationChanged(conversationID):
                state.activeConversationId = conversationID
                state.lastTranscriptMessage = nil
                return updateRecordingKeyIfNeeded(&state)

            case .pauseForPlayback:
                guard state.isPausedForPlayback == false else { return .none }
                state.isPausedForPlayback = true
                guard state.recording.isRecording,
                      let transcriptionID = state.activeTranscriptionID
                else {
                    return .cancel(id: CancelID.autoSubmit)
                }
                return .merge(
                    .cancel(id: CancelID.autoSubmit),
                    pauseTranscription(transcriptionID)
                )

            case .resumeForPlayback:
                guard state.isPausedForPlayback else { return .none }
                state.isPausedForPlayback = false
                guard state.recording.isRecording,
                      let transcriptionID = state.activeTranscriptionID
                else {
                    return resetAutoSubmitTimer(state)
                }
                return .merge(
                    resetAutoSubmitTimer(state),
                    resumeTranscription(transcriptionID)
                )

            case let .autoSubmitTimerFired(transcriptionID):
                guard state.recording.isRecording,
                      state.isPausedForPlayback == false,
                      state.activeTranscriptionID == transcriptionID,
                      let sessionState = state.sessionState
                else {
                    return .none
                }
                let message = state.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
                let nextTranscriptionID = uuid.next()
                logger.info(
                    "Auto-submitting long transcription",
                    metadata: [
                        "transcriptionId": .string(transcriptionID.uuidString),
                        "nextTranscriptionId": .string(nextTranscriptionID.uuidString)
                    ]
                )
                state.activeTranscriptionID = nextTranscriptionID
                state.previewText = ""
                state.error = nil
                state.isPreparing = true
                state.isPausedForPlayback = false

                var effects: [Effect<Action>] = [
                    .cancel(id: CancelID.transcription),
                    startRecording(
                        sessionState: sessionState,
                        transcriptionID: nextTranscriptionID,
                        previousTranscriptionID: transcriptionID,
                        languageCode: state.languageCode?.nonEmpty
                    )
                ]

                if let message = message.nonEmpty {
                    effects.append(.send(.delegate(.sendMessage(message))))
                }

                return .merge(effects)

            }
        }
    }
}

private extension ChatAudioFeature {
    func observeSetupSnapshot() -> Effect<Action> {
        .run { [setupAggregator] send in
            await setupAggregator.start()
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
        state.previewText = ""
        state.error = nil
        state.isPreparing = true
        state.isPausedForPlayback = false

        return .merge(
            .cancel(id: CancelID.autoSubmit),
            .cancel(id: CancelID.transcription),
            startRecording(
                sessionState: sessionState,
                transcriptionID: newTranscriptionID,
                previousTranscriptionID: currentTranscriptionID,
                languageCode: state.languageCode?.nonEmpty
            )
        )
    }

    func teardownTranscriptionOnDisappear(transcriptionID: UUID?) -> Effect<Action> {
        .run { [setupAggregator, capabilitySessions, logger] _ in
            await setupAggregator.stop()
            guard let transcriptionID else { return }
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    try await session.endTranscribe(transcriptionID: transcriptionID)
                }
            } catch {
                logger.debug(
                    "Failed to end transcription on disappear",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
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

    func resetAutoSubmitTimer(_ state: State) -> Effect<Action> {
        guard state.recording.isRecording,
              state.isPausedForPlayback == false,
              let transcriptionID = state.activeTranscriptionID
        else {
            return .cancel(id: CancelID.autoSubmit)
        }
        return autoSubmitTimer(for: transcriptionID)
    }

    func autoSubmitTimer(for transcriptionID: UUID) -> Effect<Action> {
        .run { [clock] send in
            do {
                try await clock.sleep(for: .seconds(60))
            } catch is CancellationError {
                return
            }
            await send(.autoSubmitTimerFired(transcriptionID))
        }
        .cancellable(id: CancelID.autoSubmit, cancelInFlight: true)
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
                    message: "Unable to start recording.",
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
        state.recording.intentID = nil
        state.previewText = ""
        state.error = nil
        state.isPreparing = false
        state.resumeRecordingAfterLifecycle = true
        let transcriptionID = state.activeTranscriptionID
        state.activeTranscriptionID = nil
        clearRecordingIntent(&state)
        return .merge(
            .cancel(id: CancelID.autoSubmit),
            endTranscription(transcriptionID)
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
        state.isPausedForPlayback = false
    }

    func stopRecordingForLifecycle(_ state: inout State) -> Effect<Action> {
        guard state.recording.isRecording else { return .none }
        logger.info(
            "Stopping transcription due to app resigning active",
            metadata: ["transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil")]
        )
        let transcriptionID = state.activeTranscriptionID
        state.resumeRecordingAfterLifecycle = true
        state.recording.intentID = nil
        state.previewText = ""
        state.error = nil
        state.isPreparing = false
        state.isPausedForPlayback = false
        state.activeTranscriptionID = nil
        clearRecordingIntent(&state)
        return .merge(
            .cancel(id: CancelID.autoSubmit),
            .cancel(id: CancelID.transcription),
            endTranscription(transcriptionID)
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
    enum RecordingPreparationError: Error {
        case missingModelSelection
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
