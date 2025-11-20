import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
    import UIKit
#else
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
        var transcript = TranscriptState()
        var isRecording = false
        var error: String?
        var lastModelID: String?
        var isObserving = false
        var isPermissionPromptPresented = false
        var autoCommit = AutoCommitState()
        var activeSelectionID: String?
        var pendingConfigRestart = false
        var isPreparing = false
        var activeTranscriptionID: UUID?
        var activeConversationId: UUID?
        var interaction: ChatAudioInteraction = .text
        var autoStart = AutoStartState()
        var isActuallyRecording: Bool {
            mode == .recording && isRecording
        }

        struct AutoStartFallback: Equatable {
            enum CTA: Equatable {
                case openSettings
                case retryAudio
            }

            var message: String
            var cta: CTA
        }

        struct AutoCommitState: Equatable {
            var isPending = false
            var shouldResumeRecording = false
            var shouldKeepRecordingMode = false

            mutating func reset() {
                self = .init()
            }
        }

        struct TranscriptState: Equatable {
            var text: String = ""
            var segments: [TranscriptionEvent.Segment] = []
            var isFinal = false
            var shouldAutoSend = true

            mutating func clear() {
                text = ""
                segments = []
                isFinal = false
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
                state.clearTranscript()
                state.error = nil
                state.isPermissionPromptPresented = false
                state.autoCommit.reset()
                state.activeSelectionID = nil
                state.pendingConfigRestart = false
                state.isPreparing = false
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
                    state.autoStart.failureCount = 0
                }
                state.error = nil
                state.mode = .recording
                state.isRecording = true
                state.clearTranscript()
                state.transcript.shouldAutoSend = true
                state.isPermissionPromptPresented = false
                state.autoCommit.reset()
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                state.isPreparing = true
                state.autoStart.isAutoStarting = isAutoStart
                if isAutoStart == false {
                    state.autoStart.resetSoft()
                    state.autoStart.pendingInteractionFallback = nil
                    state.autoStart.fallback = nil
                }
                let transcriptionID = UUID()
                state.activeTranscriptionID = transcriptionID
                return startRecording(
                    sessionState: sessionState,
                    previousModelID: state.lastModelID,
                    transcriptionID: transcriptionID
                )

            case .stopTapped:
                guard state.isRecording else { return .none }
                state.isRecording = false
                state.mode = .reviewing
                // Stopping early intentionally cancels the pending transcript — only Whisper's `.final`
                // events auto-send in the current iteration; a review UI might land later.
                state.transcript.shouldAutoSend = false
                state.transcript.isFinal = false
                state.autoCommit.reset()
                state.isPreparing = false
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                state.autoStart.isAutoStarting = false
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                return .merge(
                    .cancel(id: CancelID.autoCommit),
                    endTranscription(transcriptionID)
                )

            case .cancelTapped:
                state.isRecording = false
                state.mode = .idle
                state.clearTranscript()
                state.error = nil
                state.transcript.shouldAutoSend = true
                state.isPermissionPromptPresented = false
                state.autoCommit.reset()
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
                state.isPreparing = false
                state.autoStart.isAutoStarting = false
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                return .merge(
                    .cancel(id: CancelID.transcription),
                    .cancel(id: CancelID.autoCommit),
                    endTranscription(transcriptionID)
                )

            case let .transcriptionEvent(.partial(snapshot)):
                state.permissionStatus = .granted
                state.transcript.text = snapshot.text
                state.transcript.segments = snapshot.segments
                state.error = nil
                state.transcript.isFinal = false
                state.autoStart.resetSoft()
                state.isPreparing = false
                state.isPermissionPromptPresented = false
                if state.mode != .recording {
                    state.mode = .recording
                }
                return scheduleAutoCommit()

            case let .transcriptionEvent(.final(snapshot)):
                state.permissionStatus = .granted
                state.transcript.text = snapshot.text
                state.transcript.segments = snapshot.segments
                state.error = nil
                state.transcript.isFinal = true
                state.autoStart.resetSoft()
                state.isPreparing = false
                state.isPermissionPromptPresented = false
                if state.autoCommit.isPending {
                    state.autoCommit.isPending = false
                    return .send(.commitTranscript)
                }
                if state.transcript.shouldAutoSend, state.isActuallyRecording {
                    state.autoCommit.shouldKeepRecordingMode = true
                    state.autoCommit.shouldResumeRecording = true
                    let transcriptionID = state.activeTranscriptionID
                    state.activeTranscriptionID = nil
                    return .merge(
                        .send(.commitTranscript),
                        endTranscription(transcriptionID)
                    )
                }
                return scheduleAutoCommit()

            case .transcriptionEvent(.finished):
                state.activeTranscriptionID = nil
                let cancelAutoCommit: Effect<Action> = .cancel(id: CancelID.autoCommit)
                if state.autoCommit.shouldResumeRecording {
                    state.autoCommit.reset()
                    guard
                        state.isRecording,
                        let sessionState = state.sessionState,
                        sessionState.phase == .connected
                    else {
                        state.isRecording = false
                        state.mode = .idle
                        state.isPreparing = false
                        state.autoStart.isAutoStarting = false
                        return cancelAutoCommit
                    }
                    let transcriptionID = UUID()
                    state.activeTranscriptionID = transcriptionID
                    return .merge(
                        startRecording(
                            sessionState: sessionState,
                            previousModelID: state.lastModelID,
                            transcriptionID: transcriptionID
                        ),
                        cancelAutoCommit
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
                        state.isPreparing = false
                        state.autoStart.isAutoStarting = false
                        return cancelAutoCommit
                    }
                    state.isRecording = true
                    state.mode = .recording
                    state.isPreparing = true
                    let transcriptionID = UUID()
                    state.activeTranscriptionID = transcriptionID
                    return .merge(
                        startRecording(
                            sessionState: sessionState,
                            previousModelID: state.lastModelID,
                            transcriptionID: transcriptionID
                        ),
                        cancelAutoCommit
                    )
                }
                state.autoCommit.reset()
                state.isRecording = false
                state.isPreparing = false
                if state.mode == .recording {
                    state.mode = .idle
                }
                state.autoStart.isAutoStarting = false
                return cancelAutoCommit

            case let .transcriptionEvent(.error(message)):
                state.isRecording = false
                state.mode = .idle
                state.transcript.shouldAutoSend = false
                state.error = message
                state.transcript.isFinal = false
                state.isPreparing = false
                state.autoCommit.reset()
                state.pendingConfigRestart = false
                state.activeSelectionID = nil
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
                let trimmed = state.transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return .none }
                state.clearTranscript()
                if state.autoCommit.shouldKeepRecordingMode {
                    state.autoCommit.shouldKeepRecordingMode = false
                } else {
                    state.mode = .idle
                }
                state.error = nil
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
                let trimmed = state.transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else {
                    return .cancel(id: CancelID.autoCommit)
                }
                state.autoCommit.shouldKeepRecordingMode = state.isActuallyRecording
                guard state.isActuallyRecording else {
                    return .merge(
                        .send(.commitTranscript),
                        .cancel(id: CancelID.autoCommit)
                    )
                }
                state.autoCommit.isPending = true
                state.autoCommit.shouldResumeRecording = true
                let transcriptionID = state.activeTranscriptionID
                state.activeTranscriptionID = nil
                return .merge(
                    endTranscription(transcriptionID),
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
        previousModelID: String?,
        transcriptionID: UUID
    ) -> Effect<Action> {
        let inventory = sessionState.inventory
        return .run { [capabilityStore, capabilitySessions, logger] send in
            do {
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
                let params = STTParams(
                    modelID: requestedModelID,
                    fallbackModelID: fallback,
                    languageCode: languageCode
                )

                await send(._activeSelectionUpdated(requestedModelID))

                logger.debug(
                    "Starting STT transcription",
                    metadata: [
                        "modelID": .string(resolvedModelID),
                        "fallback": .string(fallback),
                        "language": .string(languageCode ?? "nil")
                    ]
                )

                try await capabilitySessions.withSttSession { session, _ in
                    try await session.startTranscribe(
                        SttTranscriptionRequest(
                            transcriptionID: transcriptionID,
                            params: params
                        )
                    )
                    await send(._preparedModel(resolvedModelID))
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
        state.clearTranscript()
        state.error = nil
        state.transcript.shouldAutoSend = true
        state.autoCommit.reset()
        state.pendingConfigRestart = false
        state.activeSelectionID = nil
        state.isPreparing = false
        state.autoStart.resetSoft()
        let transcriptionID = state.activeTranscriptionID
        state.activeTranscriptionID = nil
        return .merge(
            .cancel(id: CancelID.autoCommit),
            endTranscription(transcriptionID)
        )
    }

    func requestConfigRestart(_ state: inout State) -> Effect<Action> {
        guard state.isRecording else { return .none }
        state.isRecording = false
        state.pendingConfigRestart = true
        state.autoCommit.reset()
        state.clearTranscript()
        state.error = nil
        state.isPreparing = true
        state.autoStart.resetSoft()
        let transcriptionID = state.activeTranscriptionID
        state.activeTranscriptionID = nil
        return .merge(
            .cancel(id: CancelID.autoCommit),
            endTranscription(transcriptionID)
        )
    }

    func attemptAutoStartRecording(_ state: inout State) -> Effect<Action> {
        guard state.interaction == .audio else { return .none }
        guard state.mode == .idle else { return .none }
        guard state.activeConversationId != nil else { return .none }
        guard state.isActuallyRecording == false else { return .none }
        guard state.isPreparing == false else { return .none }
        guard state.pendingConfigRestart == false else { return .none }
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
        guard state.autoStart.fallback == nil else { return .none }
        state.autoStart.fallback = reason.fallback
        state.autoStart.pendingInteractionFallback = .text
        state.interaction = .text
        state.autoStart.isAutoStarting = false
        state.isRecording = false
        state.mode = .idle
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

    static func isPermissionError(_ message: String) -> Bool {
        message
            .localizedCaseInsensitiveContains("microphone access is required for transcription")
    }
}

private func openSystemSettings() async {
#if os(iOS)
    await MainActor.run {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        UIApplication.shared.open(url)
    }
#elseif os(macOS)
    await MainActor.run {
        guard let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else {
            return
        }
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
