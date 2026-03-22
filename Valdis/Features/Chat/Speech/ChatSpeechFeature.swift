import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatSpeechFeature {
    @ObservableState
    struct State: Equatable {
        enum Status: Equatable {
            case idle
            case preparing
            case speaking
        }

        var status: Status = .idle
        var sessionState: SessionState?
        var playbackKey = PlaybackKey()
        var activeSynthesisID: UUID?
        var preparedProviderID: UUID?
        var preparedResourceID: String?
        var preparedVoiceID: String?
        var errorMessage: String?
        var isObservingSession = false
        var currentAmplitude: Double = 0
        var isPlaybackPaused = false
        var isPauseSupported = true

        init(
            status: Status = .idle,
            sessionState: SessionState? = nil,
            playbackKey: PlaybackKey = .init(),
            activeSynthesisID: UUID? = nil,
            preparedProviderID: UUID? = nil,
            preparedResourceID: String? = nil,
            preparedVoiceID: String? = nil,
            errorMessage: String? = nil,
            isObservingSession: Bool = false,
            currentAmplitude: Double = 0,
            isPlaybackPaused: Bool = false,
            isPauseSupported: Bool = true
        ) {
            self.status = status
            self.sessionState = sessionState
            self.playbackKey = playbackKey
            self.activeSynthesisID = activeSynthesisID
            self.preparedProviderID = preparedProviderID
            self.preparedResourceID = preparedResourceID
            self.preparedVoiceID = preparedVoiceID
            self.errorMessage = errorMessage
            self.isObservingSession = isObservingSession
            self.currentAmplitude = currentAmplitude
            self.isPlaybackPaused = isPlaybackPaused
            self.isPauseSupported = isPauseSupported
        }
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case dismissError
        case sessionStateUpdated(SessionState)
        case setPlaybackKey(PlaybackKey)
        case ttsSelectionUpdated(RoleSelectionRecord?)
        case stop
        case ttsEvent(TextToSpeechEvent)
        case playbackFinished(UUID?)
        case playbackFailed(AppError)
        case preparedSelection(UUID, String, String?)
        case amplitudeUpdated(Double)
        case pauseSupportUpdated(Bool)
        case pausePlayback
        case resumePlayback
    }

    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    @Dependency(\.capabilityEvents) private var capabilityEvents
    @Dependency(\.textToSpeech) private var textToSpeech
    private let logger = Logger(label: "Chat.SpeechFeature")

    private enum CancelID: Hashable {
        case session
        case playback
        case amplitude
        case selection
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                guard state.isObservingSession == false else { return .none }
                state.isObservingSession = true
                return .merge(
                    observeSessionState(),
                    observeTtsSelectionChanges()
                )

            case .onDisappear:
                state.isObservingSession = false
                return .merge(
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.selection)
                )

            case .dismissError:
                state.errorMessage = nil
                return .none

            case let .sessionStateUpdated(sessionState):
                state.sessionState = sessionState
                if sessionState.phase != .connected {
                    state.status = .idle
                    state.activeSynthesisID = nil
                    state.playbackKey = PlaybackKey()
                    state.currentAmplitude = 0
                    state.isPlaybackPaused = false
                    state.isPauseSupported = false
                    return .merge(
                        .cancel(id: CancelID.playback),
                        .cancel(id: CancelID.amplitude),
                        stopPlayback(),
                        setPauseState(isPaused: false)
                    )
                }
                return refreshPauseSupport()

            case let .setPlaybackKey(key):
                if key == state.playbackKey {
                    return .none
                }
                let trimmed = key.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let shouldStop = trimmed.isEmpty
                state.playbackKey = key
                guard shouldStop == false else {
                    state.status = .idle
                    state.activeSynthesisID = nil
                    state.playbackKey = PlaybackKey()
                    state.currentAmplitude = 0
                    state.isPlaybackPaused = false
                    return .merge(
                        .cancel(id: CancelID.playback),
                        .cancel(id: CancelID.amplitude),
                        stopPlayback(),
                        setPauseState(isPaused: false)
                    )
                }
                guard let conversationID = key.conversationID else { return .none }
                state.status = .preparing
                state.errorMessage = nil
                state.isPlaybackPaused = false
                return play(text: trimmed, conversationID: conversationID, messageID: key.messageID)

            case let .ttsSelectionUpdated(selection):
                guard state.status != .idle else { return .none }
                let providerMatches = selection?.instanceId == state.preparedProviderID
                let resourceMatches = selection?.resourceID == state.preparedResourceID
                let voiceMatches = TTSParams.from(data: selection?.paramsJSON)?.voiceID == state.preparedVoiceID
                guard providerMatches, resourceMatches, voiceMatches else {
                    state.status = .idle
                    state.activeSynthesisID = nil
                    state.playbackKey = PlaybackKey()
                    state.currentAmplitude = 0
                    state.isPlaybackPaused = false
                    return .merge(
                        .cancel(id: CancelID.playback),
                        .cancel(id: CancelID.amplitude),
                        stopPlayback(),
                        setPauseState(isPaused: false)
                    )
                }
                return .none

            case .stop:
                state.status = .idle
                state.activeSynthesisID = nil
                state.playbackKey = PlaybackKey()
                state.currentAmplitude = 0
                state.isPlaybackPaused = false
                return .merge(
                    .cancel(id: CancelID.playback),
                    .cancel(id: CancelID.amplitude),
                    stopPlayback(),
                    setPauseState(isPaused: false)
                )

            case let .ttsEvent(.started(synthesisID)):
                state.activeSynthesisID = synthesisID
                state.status = .speaking
                state.errorMessage = nil
                return observeAmplitude()

            case let .ttsEvent(.failed(synthesisID, error)):
                if state.activeSynthesisID == synthesisID {
                    state.activeSynthesisID = nil
                }
                state.playbackKey = PlaybackKey()
                state.status = .idle
                state.errorMessage = error.userFacingMessage
                state.currentAmplitude = 0
                state.isPlaybackPaused = false
                return .merge(
                    .cancel(id: CancelID.amplitude),
                    setPauseState(isPaused: false)
                )

            case let .preparedSelection(providerID, resourceID, voiceID):
                state.preparedProviderID = providerID
                state.preparedResourceID = resourceID
                state.preparedVoiceID = voiceID
                return .none

            case let .playbackFinished(synthesisID):
                if synthesisID == nil || synthesisID == state.activeSynthesisID {
                    state.activeSynthesisID = nil
                    state.status = .idle
                }
                state.playbackKey = PlaybackKey()
                state.currentAmplitude = 0
                state.isPlaybackPaused = false
                return .merge(
                    .cancel(id: CancelID.amplitude),
                    setPauseState(isPaused: false)
                )

            case let .playbackFailed(error):
                state.status = .idle
                state.activeSynthesisID = nil
                state.playbackKey = PlaybackKey()
                state.errorMessage = error.userFacingMessage
                state.currentAmplitude = 0
                state.isPlaybackPaused = false
                return .merge(
                    .cancel(id: CancelID.amplitude),
                    setPauseState(isPaused: false)
                )

            case let .amplitudeUpdated(amplitude):
                state.currentAmplitude = amplitude
                return .none

            case let .pauseSupportUpdated(isSupported):
                state.isPauseSupported = isSupported
                if isSupported == false {
                    state.isPlaybackPaused = false
                }
                return .none

            case .pausePlayback:
                guard state.isPauseSupported, state.status == .speaking, state.isPlaybackPaused == false else { return .none }
                state.isPlaybackPaused = true
                return setPauseState(isPaused: true)

            case .resumePlayback:
                guard state.isPauseSupported, state.status == .speaking, state.isPlaybackPaused else { return .none }
                state.isPlaybackPaused = false
                return setPauseState(isPaused: false)
            }
        }
    }
}

private extension ChatSpeechFeature {
    func observeSessionState() -> Effect<Action> {
        .run { [capabilitySessions] send in
            let stream = capabilitySessions.observe(.tts, replayCurrent: true)
            for await state in stream {
                guard Task.isCancelled == false else { break }
                await send(.sessionStateUpdated(state))
            }
        }
        .cancellable(id: CancelID.session, cancelInFlight: true)
    }

    func observeTtsSelectionChanges() -> Effect<Action> {
        .run { [capabilityEvents, capabilityStore] send in
            let stream = capabilityEvents.subscribe()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                guard case .roleSelectionUpdated(.tts) = event else { continue }
                let selection = await MainActor.run {
                    capabilityStore().withState { state in
                        state.entry(for: .tts).selection
                    }
                }
                await send(.ttsSelectionUpdated(selection))
            }
        }
        .cancellable(id: CancelID.selection, cancelInFlight: true)
    }

    func stopPlayback() -> Effect<Action> {
        .run { [textToSpeech] _ in
            await textToSpeech.stop()
        }
    }

    func observeAmplitude() -> Effect<Action> {
        .run { [textToSpeech] send in
            let stream = textToSpeech.amplitudeStream()
            for await sample in stream {
                guard Task.isCancelled == false else { break }
                await send(.amplitudeUpdated(sample))
            }
            guard Task.isCancelled == false else { return }
            await send(.amplitudeUpdated(0))
        }
        .cancellable(id: CancelID.amplitude, cancelInFlight: true)
    }

    func setPauseState(isPaused: Bool) -> Effect<Action> {
        .run { [textToSpeech] _ in
            await textToSpeech.setPaused(isPaused)
        }
    }

    func refreshPauseSupport() -> Effect<Action> {
        .run { [textToSpeech] send in
            await send(.pauseSupportUpdated(await textToSpeech.supportsPause()))
        }
    }

    func play(text: String, conversationID _: UUID, messageID _: UUID?) -> Effect<Action> {
        .run { [capabilityStore, textToSpeech, logger] send in
            do {
                await textToSpeech.setPaused(false)
                let selection = await MainActor.run {
                    capabilityStore().withState { $0.entry(for: .tts) }
                }

                guard let selectionRecord = selection.selection else {
                    throw AppError(code: .tts(.selectionMissing))
                }

                let providerID = selectionRecord.instanceId
                let params = TTSParams.from(data: selectionRecord.paramsJSON)
                    ?? (selection.provider?.kind == .ttsKit
                        ? TTSParams()
                        : TTSParams(voiceID: selectionRecord.resourceID))
                let voiceID = params.voiceID
                    ?? (selection.provider?.kind == .ttsKit ? nil : selectionRecord.resourceID)

                try await textToSpeech.prepare(providerID, selectionRecord.resourceID, params)
                await send(.preparedSelection(providerID, selectionRecord.resourceID, voiceID))

                let sanitized = text.sanitizedForTTS()
                guard sanitized.isEmpty == false else {
                    logger.info("Skipping TTS playback: sanitized text is empty")
                    await send(.playbackFinished(nil))
                    return
                }

                let stream = try await textToSpeech.speak(sanitized)
                var lastSynthesisID: UUID?
                for await event in stream {
                    guard Task.isCancelled == false else { break }
                    switch event {
                    case let .started(id):
                        lastSynthesisID = id
                        await send(.ttsEvent(.started(id)))
                    case let .failed(id, error):
                        lastSynthesisID = id
                        await send(.ttsEvent(.failed(id, error)))
                    }
                }
                if Task.isCancelled == false {
                    await send(.playbackFinished(lastSynthesisID))
                }
            } catch is CancellationError {
                logger.debug("TTS playback cancelled")
            } catch let error as AppError {
                await send(.playbackFailed(error))
            } catch {
                logger.warning("TTS playback failed", metadata: ["error": .string(String(describing: error))])
                await send(.playbackFailed(AppError.from(error)))
            }
        }
        .cancellable(id: CancelID.playback, cancelInFlight: true)
    }
}

private extension String {
    func sanitizedForTTS() -> String {
        var result = ""
        var lastWasSpace = false

        for scalar in unicodeScalars {
            guard let mapped = Self.mappedScalarForTTS(scalar) else { continue }
            if mapped == " " {
                if lastWasSpace { continue }
                lastWasSpace = true
                result.append(mapped)
                continue
            }
            lastWasSpace = false
            result.append(mapped)
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mappedScalarForTTS(_ scalar: UnicodeScalar) -> String? {
        let category = scalar.properties.generalCategory

        // Skip emoji unless they are plain decimal numbers
        let isNumber = category == .decimalNumber
        if isNumber == false && (scalar.properties.isEmoji || scalar.properties.isEmojiPresentation) {
            return nil
        }

        if scalar.properties.isVariationSelector || category == .format {
            return nil
        }

        // Normalize common punctuation that TTS spells out
        switch scalar.value {
        case 0x2013, 0x2014, 0x2015, 0x2212: // en dash, em dash, horizontal bar, minus
            return "-"
        case 0x2018, 0x2019, 0x201A: // single quotes variants
            return "'"
        case 0x201C, 0x201D, 0x00AB, 0x00BB: // double quotes variants
            return "\""
        case 0x2026: // ellipsis
            return "..."
        case 0x00A0: // non-breaking space
            return " "
        default:
            break
        }

        switch category {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator:
            return " "
        case .control, .surrogate, .privateUse, .unassigned:
            return nil
        default:
            return String(scalar)
        }
    }
}
