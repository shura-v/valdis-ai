import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatAudioFeature {
    @ObservableState
    struct State: Equatable {
        enum PermissionStatus: Equatable {
            case unknown
            case granted
            case denied
        }

        var permissionStatus: PermissionStatus = .unknown
        var sttSnapshot = SetupAggregator.Snapshot(channels: [:])
        var sessionState: SessionState?
        var transcript = TranscriptState()
        var recording = RecordingContext()
        var error: String?
        var isObserving = false
        var isPermissionPromptPresented = false
        var isPreparing = false
        var activeTranscriptionID: UUID?
        var activeConversationId: UUID?
        var interaction: ChatAudioInteraction = .text
        var autoStart = AutoStartState()

        struct AutoStartFallback: Equatable {
            enum CTA: Equatable {
                case openSettings
                case retryAudio
            }

            var message: String
            var cta: CTA
        }

        struct TranscriptState: Equatable {
            var text: String = ""
            var segments: [TranscriptionEvent.Segment] = []
            var isFinal = false
            var shouldAutoSend = true
            var consumedSegmentCount = 0

            mutating func clear() {
                text = ""
                segments = []
                isFinal = false
                consumedSegmentCount = 0
            }
        }

        struct AutoStartState: Equatable {
            var isAutoStarting = false
            var failureCount = 0
            var pendingInteractionFallback: ChatAudioInteraction?
            var fallback: AutoStartFallback?

            mutating func resetSoft() {
                isAutoStarting = false
                failureCount = 0
            }

            mutating func resetHard() {
                self = .init()
            }
        }

        struct RecordingContext: Equatable, Sendable {
            var isRecording = false // mic should be live
            var intentID: UUID? // tap that initiated the current recording intent
            var key: RecordingKey? // composed context key (intent + STT channels + conversation)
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
        case recordButtonTapped(isAutoStart: Bool = false)
        case stopTapped
        case transcriptionEvent(TranscriptionEvent)
        case commitTranscript
        case delegate(DelegateAction)
        case permissionAlertDismissed
        case openSettingsButtonTapped
        case autoCommitFired
        case activeConversationChanged(UUID?)
        case interactionModeChanged(ChatAudioInteraction)
        case interactionFallbackHandled
        case autoStartFallbackDismissed
    }

    struct RecordingKey: Equatable, Sendable {
        var intentID: UUID
        var sttChannel: SetupAggregator.CapabilityChannels?
        var conversationID: UUID?
    }

    @Dependency(\.setupAggregator) private var setupAggregator
    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    @Dependency(\.appSettingsOpener) private var appSettingsOpener
    @Dependency(\.continuousClock) private var clock
    @Dependency(\.uuid) private var uuid
    private let logger = Logger(label: "Chat.AudioFeature")
    private static let autoStartFailureThreshold = 2

    private enum CancelID: Hashable {
        case setupSnapshot
        case session
        case transcription
        case autoCommit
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
                    attemptAutoStartRecording(&state)
                )

            case .onDisappear:
                guard state.isObserving else { return .none }
                state.isObserving = false
                state.recording.isRecording = false
                state.clearTranscript()
                state.error = nil
                state.isPermissionPromptPresented = false
                state.autoCommitPending = false
                state.isPreparing = false
                clearRecordingIntent(&state)
                state.autoStart.resetHard()
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                return .merge(
                    .cancel(id: CancelID.setupSnapshot),
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.transcription),
                    .cancel(id: CancelID.autoCommit),
                    teardownTranscriptionOnDisappear(transcriptionID: transcriptionID)
                )

            case let .setupSnapshotUpdated(snapshot):
                state.sttSnapshot = snapshot
                let keyEffect = updateRecordingKeyIfNeeded(
                    &state,
                    allowRestart: state.hasSetupIssue == false
                )
                return .merge(
                    attemptAutoStartRecording(&state),
                    keyEffect
                )

            case let .sttSessionUpdated(sessionState):
                state.sessionState = sessionState
                return .merge(
                    attemptAutoStartRecording(&state),
                    updateRecordingKeyIfNeeded(&state)
                )

            case let .recordButtonTapped(isAutoStart):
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
                if isAutoStart == false {
                    state.autoStart.failureCount = 0
                }
                state.error = nil
                state.recording.isRecording = true
                state.clearTranscript()
                state.transcript.shouldAutoSend = true
                state.isPermissionPromptPresented = false
                state.autoCommitPending = false
                state.isPreparing = true
                state.autoStart.isAutoStarting = isAutoStart
                let intentID = uuid.next()
                state.recording.intentID = intentID
                state.recording.key = Self.makeRecordingKey(for: state)
                if isAutoStart == false {
                    state.autoStart.resetSoft()
                    state.autoStart.pendingInteractionFallback = nil
                    state.autoStart.fallback = nil
                }
                let transcriptionID = uuid.next()
                state.activeTranscriptionID = transcriptionID
                return startRecording(
                    sessionState: sessionState,
                    transcriptionID: transcriptionID
                )

            case .stopTapped:
                guard state.recording.isRecording else { return .none }
                state.recording.isRecording = false
                logger.info(
                    "Transcription stop tapped",
                    metadata: ["transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil")]
                )
                state.clearTranscript()
                state.error = nil
                state.transcript.shouldAutoSend = true
                state.transcript.isFinal = false
                state.autoCommitPending = false
                state.isPreparing = false
                state.autoStart.isAutoStarting = false
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                clearRecordingIntent(&state)
                return .merge(
                    .cancel(id: CancelID.autoCommit),
                        endTranscription(transcriptionID)
                    )

            case let .transcriptionEvent(.partial(snapshot)):
                logger.debug(
                    "Transcription partial",
                    metadata: [
                        "confirmedCount": .string("\(snapshot.confirmedSegments.count)"),
                        "pendingCount": .string("\(snapshot.pendingSegments.count)")
                    ]
                )
                state.permissionStatus = .granted
                state.transcript.text = snapshot.displayText
                state.transcript.segments = snapshot.confirmedSegments
                state.error = nil
                state.transcript.isFinal = false
                state.autoStart.resetSoft()
                state.isPreparing = false
                state.isPermissionPromptPresented = false
                let hasNewConfirmed = snapshot.confirmedSegments.count > state.transcript.consumedSegmentCount
                guard hasNewConfirmed else { return .none }
                state.autoCommitPending = true
                return scheduleAutoCommit()

            case let .transcriptionEvent(.final(snapshot)):
                state.permissionStatus = .granted
                state.transcript.text = snapshot.displayText
                state.transcript.segments = snapshot.confirmedSegments
                state.error = nil
                state.transcript.isFinal = true
                state.autoStart.resetSoft()
                state.isPreparing = false
                state.isPermissionPromptPresented = false
                return .none

            case .transcriptionEvent(.finished):
                logger.info(
                    "Transcription finished event",
                    metadata: ["transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil")]
                )
                state.activeTranscriptionID = nil
                let cancelAutoCommit: Effect<Action> = .cancel(id: CancelID.autoCommit)
                state.autoCommitPending = false
                state.recording.isRecording = false
                state.isPreparing = false
                state.autoStart.isAutoStarting = false
                state.clearTranscript()
                clearRecordingIntent(&state)
                return cancelAutoCommit

            case let .transcriptionEvent(.error(message)):
                logger.warning(
                    "Transcription error event",
                    metadata: [
                        "transcriptionId": .string(state.activeTranscriptionID?.uuidString ?? "nil"),
                        "reason": .string(message)
                    ]
                )
                state.recording.isRecording = false
                state.transcript.shouldAutoSend = false
                state.error = message
                state.transcript.isFinal = false
                state.transcript.consumedSegmentCount = 0
                state.isPreparing = false
                state.autoCommitPending = false
                state.activeTranscriptionID = nil
                let permissionDenied = Self.isPermissionError(message)
                if permissionDenied {
                    state.permissionStatus = .denied
                    state.isPermissionPromptPresented = true
                    state.autoStart.failureCount = 0
                } else {
                    state.isPermissionPromptPresented = false
                }
                var effects: [Effect<Action>] = [
                    .cancel(id: CancelID.autoCommit)
                ]
                if state.autoStart.isAutoStarting {
                    if permissionDenied {
                        effects.append(triggerAutoStartFallback(&state, reason: .permissionDenied))
                    } else {
                        state.autoStart.failureCount += 1
                        if state.autoStart.failureCount >= Self.autoStartFailureThreshold {
                            effects.append(triggerAutoStartFallback(&state, reason: .repeatedFailure))
                        }
                    }
                }
                state.autoStart.isAutoStarting = false
                return .merge(effects)

            case .transcriptionEvent:
                return .none

            case .commitTranscript:
                guard let message = consumeNewTranscript(&state) else { return .none }
                state.error = nil
                state.transcript.isFinal = false
                return .send(.delegate(.sendMessage(message)))

            case let .delegate(.sendMessage(message)):
                logger.info("Forwarding transcript", metadata: ["length": "\(message.count)"])
                return .none

            case .permissionAlertDismissed:
                state.isPermissionPromptPresented = false
                return .none

            case .openSettingsButtonTapped:
                state.isPermissionPromptPresented = false
                return .run { [appSettingsOpener] _ in
                    await appSettingsOpener.open()
                }

            case let .activeConversationChanged(conversationID):
                state.activeConversationId = conversationID
                return .merge(
                    attemptAutoStartRecording(&state),
                    updateRecordingKeyIfNeeded(&state)
                )

            case let .interactionModeChanged(interaction):
                state.interaction = interaction
                if interaction == .text {
                    state.autoStart.isAutoStarting = false
                    state.autoStart.pendingInteractionFallback = nil
                    return .none
                }
                return attemptAutoStartRecording(&state)

            case .interactionFallbackHandled:
                state.autoStart.pendingInteractionFallback = nil
                return .none

            case .autoStartFallbackDismissed:
                state.autoStart.fallback = nil
                return .none

            case .autoCommitFired:
                guard state.transcript.shouldAutoSend else {
                    return .cancel(id: CancelID.autoCommit)
                }
                guard let message = consumeNewTranscript(&state) else {
                    return .cancel(id: CancelID.autoCommit)
                }
                state.error = nil
                state.transcript.isFinal = false
                state.autoCommitPending = false
                return .merge(
                    .send(.delegate(.sendMessage(message))),
                    .cancel(id: CancelID.autoCommit)
                )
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
            return .merge(
                .cancel(id: CancelID.transcription),
                .cancel(id: CancelID.autoCommit)
            )
        }

        let newTranscriptionID = uuid.next()
        state.activeTranscriptionID = newTranscriptionID
        state.transcript.clear()
        state.transcript.shouldAutoSend = true
        state.transcript.isFinal = false
        state.error = nil
        state.autoCommitPending = false
        state.isPreparing = true

        return .merge(
            .cancel(id: CancelID.transcription),
            .cancel(id: CancelID.autoCommit),
            endTranscription(currentTranscriptionID),
            startRecording(
                sessionState: sessionState,
                transcriptionID: newTranscriptionID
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

    func startRecording(
        sessionState: SessionState,
        transcriptionID: UUID
    ) -> Effect<Action> {
        return .run { [capabilityStore, capabilitySessions, logger] send in
            do {
                let sttEntry = await MainActor.run {
                    capabilityStore().withState { $0.entry(for: .stt) }
                }

                guard let resolvedModelID = sttEntry.selection?.resourceID.nonEmpty else {
                    throw RecordingPreparationError.missingModelSelection
                }

                let languageCode = Self.languageCode(from: sttEntry)
                let params = STTParams(
                    languageCode: languageCode
                )

                logger.debug(
                    "Starting STT transcription",
                    metadata: [
                        "modelID": .string(resolvedModelID),
                        "language": .string(languageCode ?? "nil")
                    ]
                )

                try await capabilitySessions.withSttSession { session, _ in
                    try await session.startTranscribe(
                        SttTranscriptionRequest(
                            transcriptionID: transcriptionID,
                            modelID: resolvedModelID,
                            params: params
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
            } catch let error as ProviderError {
                logger.error("Transcription failed", metadata: ["error": "\(error)"])
                await send(
                    .transcriptionEvent(
                        .error(error.localizedDescription.nonEmpty ?? "Unable to start recording.")
                    )
                )
            } catch {
                logger.error("Failed to start audio recording", metadata: ["error": "\(error)"])
                await send(.transcriptionEvent(.error("Unable to start recording.")))
            }
        }
        .cancellable(id: CancelID.transcription, cancelInFlight: true)
    }

    func scheduleAutoCommit() -> Effect<Action> {
        let delay: Duration = .seconds(1)
        return .run { [clock, logger] send in
            logger.debug(
                "Auto commit timer started",
                metadata: ["delay": .string("\(delay)")]
            )
            try await clock.sleep(for: delay)
            logger.debug("Auto commit timer fired")
            await send(.autoCommitFired)
        }
        .cancellable(id: CancelID.autoCommit, cancelInFlight: true)
    }

    func stopRecordingForInvalidState(
        _ state: inout State
    ) -> Effect<Action> {
        guard state.recording.isRecording else { return .none }
        state.recording.isRecording = false
        state.clearTranscript()
        state.error = nil
        state.transcript.shouldAutoSend = true
        state.autoCommitPending = false
        state.isPreparing = false
        state.autoStart.resetSoft()
        let transcriptionID = state.activeTranscriptionID
        state.activeTranscriptionID = nil
        clearRecordingIntent(&state)
        return .merge(
            .cancel(id: CancelID.autoCommit),
            endTranscription(transcriptionID)
        )
    }

    static func makeRecordingKey(
        for state: State
    ) -> RecordingKey? {
        guard state.recording.isRecording else { return nil }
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
            conversationID: state.activeConversationId
        )
    }

    func clearRecordingIntent(_ state: inout State) {
        state.recording.intentID = nil
        state.recording.key = nil
    }

    func consumeNewTranscript(_ state: inout State) -> String? {
        let consumed = state.transcript.consumedSegmentCount
        let segments = state.transcript.segments
        guard consumed < segments.count else { return nil }
        let suffix = segments.dropFirst(consumed)
        state.transcript.consumedSegmentCount = segments.count
        let joined = suffix.map(\.text).joined()
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func attemptAutoStartRecording(_ state: inout State) -> Effect<Action> {
        guard state.interaction == .audio else { return .none }
        guard state.recording.intentID == nil else { return .none }
        guard state.activeConversationId != nil else { return .none }
        guard state.recording.isRecording == false else { return .none }
        guard state.isPreparing == false else { return .none }
        guard state.permissionStatus != .denied else { return .none }
        guard state.hasSetupIssue == false else { return .none }
        guard state.autoStart.pendingInteractionFallback == nil else { return .none }
        guard state.autoStart.fallback == nil else { return .none }
        guard
            let sessionState = state.sessionState,
            sessionState.phase == .connected,
            sessionState.provider?.kind == .whisper
        else {
            return .none
        }
        return .send(.recordButtonTapped(isAutoStart: true))
    }

    func triggerAutoStartFallback(
        _ state: inout State,
        reason: AutoStartFallbackReason
    ) -> Effect<Action> {
        guard state.autoStart.fallback == nil else { return .none }
        state.autoStart.fallback = reason.fallback
        state.autoStart.pendingInteractionFallback = .text
        state.interaction = .text
        state.autoStart.isAutoStarting = false
        state.recording.isRecording = false
        state.autoStart.failureCount = 0
        return .none
    }
}

private extension ChatAudioFeature.State {
    mutating func clearTranscript() {
        transcript.clear()
    }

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

    enum AutoStartFallbackReason {
        case permissionDenied
        case repeatedFailure

        var fallback: ChatAudioFeature.State.AutoStartFallback {
            switch self {
            case .permissionDenied:
                return .init(
                    message: "Voice input is disabled. Allow microphone access in Settings.",
                    cta: .openSettings
                )
            case .repeatedFailure:
                return .init(
                    message: "Could not start the mic automatically. Continue in text mode and try again.",
                    cta: .retryAudio
                )
            }
        }
    }

    static func languageCode(from entry: CapabilityStore.State.Entry) -> String? {
        STTParams.from(data: entry.selection?.paramsJSON)?.languageCode?.nonEmpty
    }

    static func isPermissionError(_ message: String) -> Bool {
        message
            .localizedCaseInsensitiveContains("microphone access is required for transcription")
    }
}
