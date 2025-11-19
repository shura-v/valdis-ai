import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

@Reducer
struct ChatAudioFeature {
    @ObservableState
    struct State: Equatable {
        enum Mode: Equatable {
            case idle
            case recording
            case reviewing
        }

        enum PermissionStatus: Equatable {
            case unknown
            case granted
            case denied
        }

        var mode: Mode = .idle
        var permissionStatus: PermissionStatus = .unknown
        var sttSnapshot = SetupAggregator.Snapshot(channels: [:])
        var sessionState: SessionState?
        var transcript: String = ""
        var segments: [TranscriptionEvent.Segment] = []
        var isRecording = false
        var error: String?
        var lastModelID: String?
        var shouldAutoSend = true
        var isObserving = false
        var isTranscriptFinal = false
        var isPermissionPromptPresented = false
        var pendingAutoCommit = false
        var shouldResumeRecordingAfterAutoCommit = false
        var shouldKeepRecordingModeOnCommit = false
        var activeSelectionID: String?
        var pendingConfigRestart = false
        var isPreparing = false
        var activeConversationId: UUID?
        var interaction: ChatAudioInteraction = .text
        var isAutoStarting = false
        var autoStartFailureCount = 0
        var pendingInteractionFallback: ChatAudioInteraction?
        var autoStartFallback: AutoStartFallback?

        struct AutoStartFallback: Equatable {
            enum CTA: Equatable {
                case openSettings
                case retryAudio
            }

            var message: String
            var cta: CTA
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
        case cancelTapped
        case transcriptionEvent(TranscriptionEvent)
        case commitTranscript
        case delegate(DelegateAction)
        case _preparedModel(String)
        case _permissionStatusChanged(State.PermissionStatus)
        case permissionAlertDismissed
        case openSettingsButtonTapped
        case autoCommitFired
        case _activeSelectionUpdated(String?)
        case _selectionSnapshotEvaluated(String?)
        case activeConversationChanged(UUID?)
        case interactionModeChanged(ChatAudioInteraction)
        case interactionFallbackHandled
        case autoStartFallbackDismissed
    }

    @Dependency(\.setupAggregator) private var setupAggregator
    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.whisperTranscriber) private var whisperTranscriber
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    @Dependency(\.appSettingsOpener) private var appSettingsOpener
    @Dependency(\.continuousClock) private var clock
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
                state.isRecording = false
                state.mode = .idle
                state.transcript = ""
                state.segments = []
                state.error = nil
                state.isTranscriptFinal = false
                state.isPermissionPromptPresented = false
                state.pendingAutoCommit = false
                state.shouldResumeRecordingAfterAutoCommit = false
                state.shouldKeepRecordingModeOnCommit = false
                state.activeSelectionID = nil
                state.pendingConfigRestart = false
                state.isPreparing = false
                state.isAutoStarting = false
                state.autoStartFailureCount = 0
                state.pendingInteractionFallback = nil
                state.autoStartFallback = nil
                return .merge(
                    .cancel(id: CancelID.setupSnapshot),
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.transcription),
                    .cancel(id: CancelID.autoCommit),
                    .run { [setupAggregator, whisperTranscriber] _ in
                        await setupAggregator.stop()
                        await whisperTranscriber.reset()
                    }
                )

            case let .setupSnapshotUpdated(snapshot):
                let previousSnapshot = state.sttSnapshot
                let wasRecording = state.isRecording
                state.sttSnapshot = snapshot
                if state.hasSetupIssue {
                    return stopRecordingForInvalidState(&state, resetClient: true)
                }
                guard wasRecording else {
                    return attemptAutoStartRecording(&state)
                }
                let previousChannel = previousSnapshot.channels[.stt]
                let currentChannel = snapshot.channels[.stt]
                if shouldRestartForSessionChange(previous: previousChannel, current: currentChannel) {
                    return requestConfigRestart(&state)
                }
                return .merge(
                    evaluateSelectionChange(),
                    attemptAutoStartRecording(&state)
                )

            case let .sttSessionUpdated(sessionState):
                state.sessionState = sessionState
                if sessionState.phase != .connected {
                    return stopRecordingForInvalidState(&state, resetClient: false)
                }
                return attemptAutoStartRecording(&state)

            case let .recordButtonTapped(isAutoStart):
                guard state.isRecording == false else { return .none }
                guard state.hasSetupIssue == false else {
                    state.error = state.setupIssueMessage ?? "Configure speech recognition in Setup."
                    state.mode = .idle
                    return .none
                }
                guard let sessionState = state.sessionState else {
                    state.error = "Speech session unavailable."
                    state.mode = .idle
                    return .none
                }
                guard sessionState.phase == .connected else {
                    state.error = "Speech session is not connected."
                    state.mode = .idle
                    return .none
                }
                guard sessionState.provider?.kind == .whisper else {
                    state.error = "Unsupported STT provider."
                    state.mode = .idle
                    return .none
                }
                if isAutoStart == false {
                    state.autoStartFailureCount = 0
                }
                state.error = nil
                state.mode = .recording
                state.isRecording = true
                state.transcript = ""
                state.segments = []
                state.isTranscriptFinal = false
                state.shouldAutoSend = true
                state.pendingAutoCommit = false
                state.shouldResumeRecordingAfterAutoCommit = false
                state.shouldKeepRecordingModeOnCommit = false
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                state.isPreparing = true
                state.isAutoStarting = isAutoStart
                if isAutoStart == false {
                    state.autoStartFallback = nil
                    state.pendingInteractionFallback = nil
                }
                return startRecording(sessionState: sessionState, previousModelID: state.lastModelID)

            case .stopTapped:
                guard state.isRecording else { return .none }
                state.isRecording = false
                state.mode = .reviewing
                // Stopping early intentionally cancels the pending transcript — only Whisper's `.final`
                // events auto-send in the current iteration; a review UI might land later.
                state.shouldAutoSend = false
                state.isTranscriptFinal = false
                state.pendingAutoCommit = false
                state.shouldResumeRecordingAfterAutoCommit = false
                state.shouldKeepRecordingModeOnCommit = false
                state.isPreparing = false
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                state.isAutoStarting = false
                return .merge(
                    .cancel(id: CancelID.autoCommit),
                    .run { [whisperTranscriber] _ in
                        await whisperTranscriber.stopRecording()
                    }
                )

            case .cancelTapped:
                state.isRecording = false
                state.mode = .idle
                state.transcript = ""
                state.segments = []
                state.error = nil
                state.shouldAutoSend = true
                state.isTranscriptFinal = false
                state.isPermissionPromptPresented = false
                state.pendingAutoCommit = false
                state.shouldResumeRecordingAfterAutoCommit = false
                state.shouldKeepRecordingModeOnCommit = false
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                state.isPreparing = false
                state.isAutoStarting = false
                return .merge(
                    .cancel(id: CancelID.transcription),
                    .cancel(id: CancelID.autoCommit),
                    .run { [whisperTranscriber] _ in
                        await whisperTranscriber.reset()
                    }
                )

            case let .transcriptionEvent(.partial(snapshot)):
                state.permissionStatus = .granted
                state.transcript = snapshot.text
                state.segments = snapshot.segments
                state.error = nil
                state.isTranscriptFinal = false
                state.isAutoStarting = false
                state.autoStartFailureCount = 0
                if state.mode != .recording {
                    state.mode = .recording
                }
                return scheduleAutoCommit()

            case let .transcriptionEvent(.final(snapshot)):
                state.permissionStatus = .granted
                state.transcript = snapshot.text
                state.segments = snapshot.segments
                state.error = nil
                state.isTranscriptFinal = true
                state.isAutoStarting = false
                state.autoStartFailureCount = 0
                if state.pendingAutoCommit {
                    state.pendingAutoCommit = false
                    return .send(.commitTranscript)
                }
                if state.shouldAutoSend, state.isRecording {
                    state.shouldKeepRecordingModeOnCommit = true
                    state.shouldResumeRecordingAfterAutoCommit = true
                    return .merge(
                        .send(.commitTranscript),
                        .run { [whisperTranscriber] _ in
                            await whisperTranscriber.stopRecording()
                        }
                    )
                }
                return scheduleAutoCommit()

            case .transcriptionEvent(.finished):
                if state.shouldResumeRecordingAfterAutoCommit {
                    state.shouldResumeRecordingAfterAutoCommit = false
                    guard
                        state.isRecording,
                        let sessionState = state.sessionState,
                        sessionState.phase == .connected
                    else {
                        state.isRecording = false
                        state.mode = .idle
                        return .none
                    }
                    return startRecording(
                        sessionState: sessionState,
                        previousModelID: state.lastModelID,
                        skipPrepare: true
                    )
                }
                if state.pendingConfigRestart {
                    state.pendingConfigRestart = false
                    guard
                        let sessionState = state.sessionState,
                        sessionState.phase == .connected
                    else {
                        state.isRecording = false
                        state.mode = .idle
                        return .none
                    }
                    state.isRecording = true
                    state.mode = .recording
                    state.isPreparing = true
                    return startRecording(
                        sessionState: sessionState,
                        previousModelID: state.lastModelID
                    )
                }
                state.isAutoStarting = false
                return .none

            case let .transcriptionEvent(.error(message)):
                state.isRecording = false
                state.mode = .idle
                state.shouldAutoSend = false
                state.error = message
                state.isTranscriptFinal = false
                state.pendingAutoCommit = false
                state.shouldResumeRecordingAfterAutoCommit = false
                state.shouldKeepRecordingModeOnCommit = false
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                var effects: [Effect<Action>] = [
                    .cancel(id: CancelID.autoCommit)
                ]
                if state.isAutoStarting {
                    state.autoStartFailureCount += 1
                    if state.autoStartFailureCount >= Self.autoStartFailureThreshold {
                        effects.append(triggerAutoStartFallback(&state, reason: .repeatedFailure))
                    }
                }
                state.isAutoStarting = false
                return .merge(effects)

            case .transcriptionEvent:
                return .none

            case .commitTranscript:
                let trimmed = state.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return .none }
                state.transcript = ""
                state.segments = []
                if state.shouldKeepRecordingModeOnCommit {
                    state.shouldKeepRecordingModeOnCommit = false
                } else {
                    state.mode = .idle
                }
                state.shouldAutoSend = true
                state.error = nil
                state.isTranscriptFinal = false
                return .send(.delegate(.sendMessage(trimmed)))

            case let .delegate(.sendMessage(message)):
                logger.info("Forwarding transcript", metadata: ["length": "\(message.count)"])
                return .none

            case let ._preparedModel(modelID):
                state.lastModelID = modelID
                return .none

            case let ._activeSelectionUpdated(selectionID):
                state.activeSelectionID = selectionID
                return .none

            case let ._selectionSnapshotEvaluated(selectionID):
                guard state.isRecording else { return .none }
                guard selectionID != state.activeSelectionID else { return .none }
                state.activeSelectionID = selectionID
                return requestConfigRestart(&state)

            case let ._permissionStatusChanged(status):
                state.permissionStatus = status
                if status == .denied {
                    state.isRecording = false
                    state.mode = .idle
                    state.isPermissionPromptPresented = true
                } else {
                    state.isPermissionPromptPresented = false
                }
                state.isPreparing = false
                let wasAutoStarting = state.isAutoStarting
                state.isAutoStarting = false
                state.autoStartFailureCount = 0
                if status == .denied, wasAutoStarting {
                    return triggerAutoStartFallback(&state, reason: .permissionDenied)
                }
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
                return attemptAutoStartRecording(&state)

            case let .interactionModeChanged(interaction):
                state.interaction = interaction
                if interaction == .text {
                    state.isAutoStarting = false
                    state.pendingInteractionFallback = nil
                    return .none
                }
                return attemptAutoStartRecording(&state)

            case .interactionFallbackHandled:
                state.pendingInteractionFallback = nil
                return .none

            case .autoStartFallbackDismissed:
                state.autoStartFallback = nil
                return .none

            case .autoCommitFired:
                guard state.shouldAutoSend else {
                    return .cancel(id: CancelID.autoCommit)
                }
                let trimmed = state.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else {
                    return .cancel(id: CancelID.autoCommit)
                }
                state.shouldKeepRecordingModeOnCommit = state.isRecording
                guard state.isRecording else {
                    return .merge(
                        .send(.commitTranscript),
                        .cancel(id: CancelID.autoCommit)
                    )
                }
                state.pendingAutoCommit = true
                state.shouldResumeRecordingAfterAutoCommit = true
                return .merge(
                    .run { [whisperTranscriber] _ in
                        await whisperTranscriber.stopRecording()
                    },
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

    func startRecording(
        sessionState: SessionState,
        previousModelID: String?,
        skipPrepare: Bool = false
    ) -> Effect<Action> {
        let inventory = sessionState.inventory
        return .run { [capabilityStore, whisperTranscriber, logger] send in
            do {
                if skipPrepare == false {
                let sttEntry = await MainActor.run {
                    capabilityStore().withState { $0.entry(for: .stt) }
                }

                let requestedModelID = sttEntry.selection?.resourceID.nonEmpty
                guard let fallback = Self.fallbackModelID(
                    preferred: previousModelID,
                    inventory: inventory
                ) ?? requestedModelID else {
                    throw RecordingPreparationError.missingModelSelection
                }

                let resolvedModelID = requestedModelID ?? fallback
                let languageCode = Self.languageCode(from: sttEntry)
                let configuration = WhisperTranscriberClient.Configuration(
                    modelID: requestedModelID,
                    fallbackModelID: fallback,
                    languageCode: languageCode
                )

                    await send(._activeSelectionUpdated(requestedModelID))

                    logger.debug(
                        "Preparing Whisper",
                        metadata: [
                            "modelID": .string(resolvedModelID),
                            "fallback": .string(fallback),
                            "language": .string(languageCode ?? "nil")
                        ]
                    )
                    try await whisperTranscriber.prepare(configuration)
                    await send(._preparedModel(resolvedModelID))
                }
                let events = try await whisperTranscriber.startRecording()
                await send(._permissionStatusChanged(.granted))
                for await event in events {
                    guard Task.isCancelled == false else { break }
                    await send(.transcriptionEvent(event))
                }
                await send(.transcriptionEvent(.finished))
            } catch is CancellationError {
                logger.info("Cancelled audio recording")
                return
            } catch let error as WhisperTranscriberClient.WhisperTranscriberError {
                logger.error("Transcriber error", metadata: ["reason": "\(error)"])
                if case .microphonePermissionDenied = error {
                    await send(._permissionStatusChanged(.denied))
                }
                await send(.transcriptionEvent(.error(Self.errorMessage(for: error))))
            } catch {
                logger.error("Failed to start audio recording", metadata: ["error": "\(error)"])
                await send(.transcriptionEvent(.error("Unable to start recording.")))
            }
        }
        .cancellable(id: CancelID.transcription, cancelInFlight: true)
    }

    func scheduleAutoCommit() -> Effect<Action> {
        .run { [clock] send in
            try await clock.sleep(for: .seconds(1))
            await send(.autoCommitFired)
        }
        .cancellable(id: CancelID.autoCommit, cancelInFlight: true)
    }

    func evaluateSelectionChange() -> Effect<Action> {
        .run { [capabilityStore] send in
            let selectionID = await MainActor.run {
                capabilityStore().withState {
                    $0.entry(for: .stt).selection?.resourceID.nonEmpty
                }
            }
            await send(._selectionSnapshotEvaluated(selectionID))
        }
    }

    func stopRecordingForInvalidState(
        _ state: inout State,
        resetClient: Bool
    ) -> Effect<Action> {
        guard state.isRecording else { return .none }
        state.isRecording = false
        state.mode = .idle
        state.transcript = ""
        state.segments = []
        state.error = nil
        state.shouldAutoSend = true
        state.isTranscriptFinal = false
        state.pendingAutoCommit = false
        state.shouldResumeRecordingAfterAutoCommit = false
        state.shouldKeepRecordingModeOnCommit = false
        state.pendingConfigRestart = false
        state.activeSelectionID = nil
        state.isPreparing = false
        state.isAutoStarting = false
        state.autoStartFailureCount = 0
        return .merge(
            .cancel(id: CancelID.autoCommit),
            .run { [whisperTranscriber] _ in
                if resetClient {
                    await whisperTranscriber.reset()
                } else {
                    await whisperTranscriber.stopRecording()
                }
            }
        )
    }

    func requestConfigRestart(_ state: inout State) -> Effect<Action> {
        guard state.isRecording else { return .none }
        state.isRecording = false
        state.pendingConfigRestart = true
        state.pendingAutoCommit = false
        state.shouldResumeRecordingAfterAutoCommit = false
        state.shouldKeepRecordingModeOnCommit = false
        state.isTranscriptFinal = false
        state.transcript = ""
        state.segments = []
        state.error = nil
        state.isPreparing = true
        state.isAutoStarting = false
        state.autoStartFailureCount = 0
        return .merge(
            .cancel(id: CancelID.autoCommit),
            .run { [whisperTranscriber] _ in
                await whisperTranscriber.stopRecording()
            }
        )
    }

    func attemptAutoStartRecording(_ state: inout State) -> Effect<Action> {
        guard state.interaction == .audio else { return .none }
        guard state.mode == .idle else { return .none }
        guard state.activeConversationId != nil else { return .none }
        guard state.isRecording == false else { return .none }
        guard state.isPreparing == false else { return .none }
        guard state.pendingConfigRestart == false else { return .none }
        guard state.permissionStatus != .denied else { return .none }
        guard state.hasSetupIssue == false else { return .none }
        guard state.pendingInteractionFallback == nil else { return .none }
        guard state.autoStartFallback == nil else { return .none }
        guard
            let sessionState = state.sessionState,
            sessionState.phase == .connected,
            sessionState.provider?.kind == .whisper
        else {
            return .none
        }
        return .send(.recordButtonTapped(isAutoStart: true))
    }

    func shouldRestartForSessionChange(
        previous: SetupAggregator.CapabilityChannels?,
        current: SetupAggregator.CapabilityChannels?
    ) -> Bool {
        guard let previous, let current else { return false }
        if previous.session?.provider?.id != current.session?.provider?.id {
            return true
        }
        if previous.session?.inventory != current.session?.inventory {
            return true
        }
        if previous.params != current.params {
            return true
        }
        return false
    }

    func triggerAutoStartFallback(
        _ state: inout State,
        reason: AutoStartFallbackReason
    ) -> Effect<Action> {
        guard state.autoStartFallback == nil else { return .none }
        state.autoStartFallback = reason.fallback
        state.pendingInteractionFallback = .text
        state.interaction = .text
        state.isAutoStarting = false
        state.isRecording = false
        state.mode = .idle
        state.autoStartFailureCount = 0
        return .none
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

    enum AutoStartFallbackReason {
        case permissionDenied
        case repeatedFailure

        var fallback: ChatAudioFeature.State.AutoStartFallback {
            switch self {
            case .permissionDenied:
                return .init(
                    message: "Голосовой ввод отключён: разрешите доступ к микрофону в настройках.",
                    cta: .openSettings
                )
            case .repeatedFailure:
                return .init(
                    message: "Не удалось автоматически включить микрофон. Продолжайте в текстовом режиме и попробуйте позже.",
                    cta: .retryAudio
                )
            }
        }
    }

    static func fallbackModelID(
        preferred: String?,
        inventory: [CapabilityInventoryItem]
    ) -> String? {
        if let preferred, inventory.contains(where: { $0.id == preferred }) {
            return preferred
        }
        if let defaultModel = inventory.first(where: { $0.sttModelMetadata?.isDefault == true })?.id {
            return defaultModel
        }
        return inventory.first?.id
    }

    static func languageCode(from entry: CapabilityStore.State.Entry) -> String? {
        STTParams.from(data: entry.selection?.paramsJSON)?.languageCode?.nonEmpty
    }

    static func errorMessage(for error: WhisperTranscriberClient.WhisperTranscriberError) -> String {
        switch error {
        case .microphonePermissionDenied:
            return "Microphone access is required for transcription."
        case .recordingAlreadyRunning:
            return "Recording already in progress."
        case .tokenizerUnavailable:
            return "Whisper tokenizer unavailable."
        case .notPrepared, .invalidModelSelection:
            return "STT model is not ready."
        case let .unsupportedSampleRate(rate):
            return "Unsupported audio sample rate: \(rate)."
        }
    }
}

private func openSystemSettings() async {
#if os(iOS)
    await MainActor.run {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
#elseif os(macOS)
    await MainActor.run {
        let settingsURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.open(settingsURL)
    }
#else
    await MainActor.run {}
#endif
}

struct AppSettingsOpener: Sendable {
    var open: @Sendable () async -> Void
}

extension AppSettingsOpener {
    static let live = AppSettingsOpener {
        await openSystemSettings()
    }

    static let noop = AppSettingsOpener {}
}

private enum AppSettingsOpenerKey: DependencyKey {
    static let liveValue = AppSettingsOpener.live
    static let testValue = AppSettingsOpener.noop
    static let previewValue = AppSettingsOpener.live
}

extension DependencyValues {
    var appSettingsOpener: AppSettingsOpener {
        get { self[AppSettingsOpenerKey.self] }
        set { self[AppSettingsOpenerKey.self] = newValue }
    }
}
