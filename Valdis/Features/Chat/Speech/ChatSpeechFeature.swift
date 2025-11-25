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
        var preparedProviderID: UUID?
        var preparedVoiceID: String?
        var activeSynthesisID: UUID?
        var activeMessageID: UUID?
        var errorMessage: String?
        var isObservingSession = false

        init(
            status: Status = .idle,
            sessionState: SessionState? = nil,
            preparedProviderID: UUID? = nil,
            preparedVoiceID: String? = nil,
            activeSynthesisID: UUID? = nil,
            activeMessageID: UUID? = nil,
            errorMessage: String? = nil,
            isObservingSession: Bool = false
        ) {
            self.status = status
            self.sessionState = sessionState
            self.preparedProviderID = preparedProviderID
            self.preparedVoiceID = preparedVoiceID
            self.activeSynthesisID = activeSynthesisID
            self.activeMessageID = activeMessageID
            self.errorMessage = errorMessage
            self.isObservingSession = isObservingSession
        }
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case sessionStateUpdated(SessionState)
        case playResponse(String)
        case playMessage(UUID, String)
        case stop
        case ttsEvent(TextToSpeechEvent)
        case playbackFinished(UUID?)
        case playbackFailed(CapabilityError)
        case preparedSelection(UUID, String)
    }

    @Dependency(\.capabilitySessions) private var capabilitySessions
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    @Dependency(\.textToSpeech) private var textToSpeech
    private let logger = Logger(label: "Chat.SpeechFeature")

    private enum CancelID: Hashable {
        case session
        case playback
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .onAppear:
                guard state.isObservingSession == false else { return .none }
                state.isObservingSession = true
                return observeSessionState()

            case .onDisappear:
                state.isObservingSession = false
                state.status = .idle
                state.activeSynthesisID = nil
                state.activeMessageID = nil
                state.errorMessage = nil
                return .merge(
                    .cancel(id: CancelID.session),
                    .cancel(id: CancelID.playback),
                    stopPlayback()
                )

            case let .sessionStateUpdated(sessionState):
                state.sessionState = sessionState
                if sessionState.phase != .connected {
                    state.status = .idle
                    state.activeSynthesisID = nil
                    state.activeMessageID = nil
                }
                if let preparedProviderID = state.preparedProviderID,
                   sessionState.provider?.id != preparedProviderID {
                    state.status = .idle
                    state.activeSynthesisID = nil
                    state.activeMessageID = nil
                }
                return .none

            case let .playResponse(text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return .none }
                state.status = .preparing
                state.errorMessage = nil
                state.activeMessageID = nil
                return play(text: trimmed, messageID: nil)

            case let .playMessage(messageID, text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else { return .none }
                state.status = .preparing
                state.errorMessage = nil
                state.activeMessageID = messageID
                return play(text: trimmed, messageID: messageID)

            case .stop:
                state.status = .idle
                state.activeSynthesisID = nil
                state.activeMessageID = nil
                return .merge(
                    .cancel(id: CancelID.playback),
                    stopPlayback()
                )

            case let .ttsEvent(.started(synthesisID)):
                state.activeSynthesisID = synthesisID
                state.status = .speaking
                state.errorMessage = nil
                return .none

            case let .ttsEvent(.failed(synthesisID, error)):
                if state.activeSynthesisID == synthesisID {
                    state.activeSynthesisID = nil
                }
                state.activeMessageID = nil
                state.status = .idle
                state.errorMessage = error.message
                return .none

            case let .preparedSelection(providerID, voiceID):
                state.preparedProviderID = providerID
                state.preparedVoiceID = voiceID
                return .none

            case let .playbackFinished(synthesisID):
                if synthesisID == nil || synthesisID == state.activeSynthesisID {
                    state.activeSynthesisID = nil
                    state.status = .idle
                }
                state.activeMessageID = nil
                return .none

            case let .playbackFailed(error):
                state.status = .idle
                state.activeSynthesisID = nil
                state.activeMessageID = nil
                state.errorMessage = error.message
                return .none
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

    func stopPlayback() -> Effect<Action> {
        .run { [textToSpeech] _ in
            await textToSpeech.stop()
        }
    }

    func play(text: String, messageID: UUID?) -> Effect<Action> {
        .run { [capabilityStore, textToSpeech, logger] send in
            do {
                let selection = await MainActor.run {
                    capabilityStore().withState { $0.entry(for: .tts).selection }
                }

                guard let selection else {
                    throw CapabilityError(code: .capabilityUnavailable, message: "TTS selection is missing.")
                }

                let providerID = selection.instanceId
                let voiceID = selection.resourceID

                try await textToSpeech.prepare(providerID, voiceID)
                await send(.preparedSelection(providerID, voiceID))

                let stream = try await textToSpeech.speak(text)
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
            } catch let error as CapabilityError {
                await send(.playbackFailed(error))
            } catch {
                logger.warning("TTS playback failed", metadata: ["error": .string(String(describing: error))])
                let capabilityError = CapabilityError(code: .capabilityUnavailable, message: String(describing: error))
                await send(.playbackFailed(capabilityError))
            }
        }
        .cancellable(id: CancelID.playback, cancelInFlight: true)
    }
}
