import ComposableArchitecture
import Foundation
import Logging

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
        case recordButtonTapped
        case stopTapped
        case cancelTapped
        case transcriptionEvent(TranscriptionEvent)
        case commitTranscript
        case delegate(DelegateAction)
        case _preparedModel(String)
        case _permissionStatusChanged(State.PermissionStatus)
    }

    @Dependency(\.setupAggregator) private var setupAggregator
    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.whisperTranscriber) private var whisperTranscriber
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    private let logger = Logger(label: "Chat.AudioFeature")

    private enum CancelID: Hashable {
        case setupSnapshot
        case session
        case transcription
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
                    observeSessionState()
                )

            case .onDisappear:
                guard state.isObserving else { return .none }
                state.isObserving = false
                state.isRecording = false
                state.mode = .idle
                state.transcript = ""
                state.segments = []
                state.error = nil
                return .merge(
                    .cancel(id: CancelID.setupSnapshot),
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.transcription),
                    .run { [setupAggregator, whisperTranscriber] _ in
                        await setupAggregator.stop()
                        await whisperTranscriber.reset()
                    }
                )

            case let .setupSnapshotUpdated(snapshot):
                state.sttSnapshot = snapshot
                if state.hasSetupIssue {
                    state.isRecording = false
                    state.mode = .idle
                }
                return .none

            case let .sttSessionUpdated(sessionState):
                state.sessionState = sessionState
                if sessionState.phase != .connected {
                    state.isRecording = false
                }
                return .none

            case .recordButtonTapped:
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
                state.error = nil
                state.mode = .recording
                state.isRecording = true
                state.transcript = ""
                state.segments = []
                state.shouldAutoSend = true
                return startRecording(sessionState: sessionState, previousModelID: state.lastModelID)

            case .stopTapped:
                guard state.isRecording else { return .none }
                state.isRecording = false
                state.mode = .reviewing
                // Stopping early intentionally cancels the pending transcript — only Whisper's `.final`
                // events auto-send in the current iteration; a review UI might land later.
                state.shouldAutoSend = false
                return .run { [whisperTranscriber] _ in
                    await whisperTranscriber.stopRecording()
                }

            case .cancelTapped:
                state.isRecording = false
                state.mode = .idle
                state.transcript = ""
                state.segments = []
                state.error = nil
                state.shouldAutoSend = true
                return .merge(
                    .cancel(id: CancelID.transcription),
                    .run { [whisperTranscriber] _ in
                        await whisperTranscriber.reset()
                    }
                )

            case let .transcriptionEvent(.partial(snapshot)):
                state.permissionStatus = .granted
                state.transcript = snapshot.text
                state.segments = snapshot.segments
                state.error = nil
                if state.mode != .recording {
                    state.mode = .recording
                }
                return .none

            case let .transcriptionEvent(.final(snapshot)):
                state.permissionStatus = .granted
                state.transcript = snapshot.text
                state.segments = snapshot.segments
                state.isRecording = false
                state.mode = .reviewing
                state.error = nil
                guard state.shouldAutoSend else { return .none }
                let trimmed = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return .none }
                return .send(.commitTranscript)

            case .transcriptionEvent(.finished):
                state.isRecording = false
                if state.mode == .recording {
                    state.mode = .reviewing
                }
                return .none

            case let .transcriptionEvent(.error(message)):
                state.isRecording = false
                state.mode = .idle
                state.shouldAutoSend = false
                state.error = message
                return .none

            case .transcriptionEvent:
                return .none

            case .commitTranscript:
                let trimmed = state.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return .none }
                state.transcript = ""
                state.segments = []
                state.mode = .idle
                state.shouldAutoSend = true
                state.error = nil
                return .send(.delegate(.sendMessage(trimmed)))

            case let .delegate(.sendMessage(message)):
                logger.info("Forwarding transcript", metadata: ["length": "\(message.count)"])
                return .none

            case let ._preparedModel(modelID):
                state.lastModelID = modelID
                return .none

            case let ._permissionStatusChanged(status):
                state.permissionStatus = status
                if status == .denied {
                    state.isRecording = false
                    state.mode = .idle
                }
                return .none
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
        previousModelID: String?
    ) -> Effect<Action> {
        let inventory = sessionState.inventory
        return .run { [capabilityStore, whisperTranscriber, logger] send in
            do {
                let entries = await MainActor.run {
                    let store = capabilityStore()
                    let sttEntry = store.withState { $0.entry(for: .stt) }
                    let ttsEntry = store.withState { $0.entry(for: .tts) }
                    return (stt: sttEntry, tts: ttsEntry)
                }

                let requestedModelID = entries.stt.selection?.resourceID.nonEmpty
                guard let fallback = Self.fallbackModelID(
                    preferred: previousModelID,
                    inventory: inventory
                ) ?? requestedModelID else {
                    throw RecordingPreparationError.missingModelSelection
                }

                let resolvedModelID = requestedModelID ?? fallback
                let languageCode = Self.languageCode(from: entries.tts)
                let configuration = WhisperTranscriberClient.Configuration(
                    modelID: requestedModelID,
                    fallbackModelID: fallback,
                    languageCode: languageCode
                )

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
                let events = try await whisperTranscriber.startRecording()
                await send(._permissionStatusChanged(.granted))
                for await event in events {
                    guard Task.isCancelled == false else { break }
                    await send(.transcriptionEvent(event))
                }
                await send(.transcriptionEvent(.finished))
            } catch is CancellationError {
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
        entry.selection?.resourceID.nonEmpty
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
