import ComposableArchitecture
import SwiftData
import SwiftUI
#if os(iOS)
    import UIKit
#endif

struct ChatAvatarSurfaceRenderer: View {
    /// STT recording/transcription state/actions.
    let audioStore: StoreOf<ChatAudioFeature>
    /// TTS playback state/actions.
    let speechStore: StoreOf<ChatSpeechFeature>
    @Binding var surface: ChatSurface
    let conversationId: UUID?
    let onStopInference: () -> Void
    let onToggleMute: () -> Void

    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>

    @Query private var conversation: [Conversation]
    @State private var speechStatus: ChatSpeechFeature.State.Status
    @State private var isSpeechPaused: Bool
    @State private var isSpeechPauseSupported: Bool
    @State private var speakAmplitude: Double
    @State private var avatarVoiceID: String? = nil
    @State private var avatarGender: AvatarGender = .unknown
    @StateObject private var avatarControl: AvatarControl

    init(
        audioStore: StoreOf<ChatAudioFeature>,
        speechStore: StoreOf<ChatSpeechFeature>,
        surface: Binding<ChatSurface>,
        conversationId: UUID?,
        onStopInference: @escaping () -> Void,
        onToggleMute: @escaping () -> Void
    ) {
        self.audioStore = audioStore
        self.speechStore = speechStore
        self._surface = surface
        self.conversationId = conversationId
        self.onStopInference = onStopInference
        self.onToggleMute = onToggleMute
        self._speechStatus = State(initialValue: speechStore.status)
        self._isSpeechPaused = State(initialValue: speechStore.isPlaybackPaused)
        self._isSpeechPauseSupported = State(initialValue: speechStore.isPauseSupported)
        self._speakAmplitude = State(initialValue: speechStore.currentAmplitude)
        self._avatarControl = StateObject(wrappedValue: AvatarControl())

        if let conversationId {
            _conversation = Query(
                filter: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false }
            )
        } else {
            _conversation = Query(
                filter: #Predicate { _ in false }
            )
        }
    }

    var body: some View {
        ChatAvatarSurfaceView(
            avatarGender: avatarGender,
            avatarControl: avatarControl,
            isRecording: audioStore.isRecording,
            isPreparing: audioStore.isPreparing,
            isStarting: audioStore.isStarting,
            isStopping: audioStore.isStopping,
            errorMessage: audioStore.error,
            statusMessage: audioStore.microphoneStatusMessage,
            conversationState: currentConversationState,
            conversationErrorMessage: currentConversationErrorMessage,
            conversationAppErrorCode: currentConversationAppErrorCode,
            isAssistantSpeaking: speechStatus == .speaking,
            isPlaybackPaused: isSpeechPaused,
            isPauseSupported: isSpeechPauseSupported,
            speakAmplitude: speakAmplitude,
            onToggleRecording: {
                if audioStore.isRecording {
                    audioStore.send(.stopTapped)
                } else {
                    audioStore.send(.recordButtonTapped)
                }
            },
            onStopInference: {
                onStopInference()
            },
            onToggleMute: {
                onToggleMute()
            },
            onCancelTap: {
                if audioStore.isRecording {
                    audioStore.send(.stopTapped)
                }
                if speechStore.status == .speaking {
                    speechStore.send(.stop)
                }
                surface = .messages
            },
            onDismissError: {
                audioStore.send(.dismissError)
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            audioStore.send(.onAppear)
            updateAvatarForVoice()
            applyAvatarAnimation(isPreparing: audioStore.isPreparing)
        }
        .onReceive(audioStore.publisher.isPreparing.removeDuplicates()) { isPreparing in
            applyAvatarAnimation(isPreparing: isPreparing)
        }
        .onReceive(speechStore.publisher.status.removeDuplicates()) { status in
            speechStatus = status
        }
        .onReceive(speechStore.publisher.isPlaybackPaused.removeDuplicates()) { paused in
            isSpeechPaused = paused
        }
        .onReceive(speechStore.publisher.isPauseSupported.removeDuplicates()) { isSupported in
            isSpeechPauseSupported = isSupported
        }
        .onReceive(speechStore.publisher.currentAmplitude.removeDuplicates()) { amplitude in
            speakAmplitude = amplitude
        }
        .onReceive(
            capabilityStore.publisher
                .map { TTSParams.from(data: $0.selection(for: .tts)?.paramsJSON)?.voiceID }
                .removeDuplicates()
        ) { _ in
            updateAvatarForVoice()
        }
        .onReceive(speechStore.publisher.preparedVoiceID.removeDuplicates()) { _ in
            updateAvatarForVoice()
        }
        .onReceive(speechStore.publisher.sessionState.removeDuplicates()) { _ in
            updateAvatarForVoice()
        }
    }

    private var currentConversationState: ConversationState {
        conversation.first?.state ?? .idle
    }

    private var currentConversationErrorMessage: String? {
        conversation.first?.lastErrorMessage.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    private var currentConversationAppErrorCode: AppErrorCode? {
        conversation.first?.lastAppErrorCode
    }

    private func updateAvatarForVoice() {
        let selection = capabilityStore.state.selection(for: .tts)
        let preparedVoiceID = speechStore.preparedVoiceID
        let inventory = speechStore.sessionState?.inventory ?? []
        let selectionVoiceID = TTSParams.from(data: selection?.paramsJSON)?.voiceID?.nonEmpty
        let resolvedVoiceID = selectionVoiceID ?? preparedVoiceID?.nonEmpty
        let voiceGender = CapabilityInventoryItem.voiceGender(forVoiceID: resolvedVoiceID, in: inventory)
        let resolvedGender = voiceGender?.avatarGender ?? .unknown
        guard resolvedVoiceID != avatarVoiceID || resolvedGender != avatarGender else { return }
        avatarVoiceID = resolvedVoiceID
        avatarGender = resolvedGender
        avatarControl.setRandomAvatar(for: resolvedGender)
    }

    private func applyAvatarAnimation(isPreparing: Bool) {
        if isPreparing {
//            avatarControl.playAnimation(.happy)
        } else {
//            avatarControl.playAnimation(.idle)
        }
    }

}
