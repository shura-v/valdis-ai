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
    let onToggleRecording: () -> Void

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
        onToggleMute: @escaping () -> Void,
        onToggleRecording: @escaping () -> Void
    ) {
        self.audioStore = audioStore
        self.speechStore = speechStore
        self._surface = surface
        self.conversationId = conversationId
        self.onStopInference = onStopInference
        self.onToggleMute = onToggleMute
        self.onToggleRecording = onToggleRecording
        self._speechStatus = State(initialValue: speechStore.withState(\.status))
        self._isSpeechPaused = State(initialValue: speechStore.withState(\.isPlaybackPaused))
        self._isSpeechPauseSupported = State(initialValue: speechStore.withState(\.isPauseSupported))
        self._speakAmplitude = State(initialValue: speechStore.withState(\.currentAmplitude))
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
                onToggleRecording()
            },
            onStopInference: {
                onStopInference()
            },
            onToggleMute: {
                onToggleMute()
            },
            onCancelTap: {
                if audioStore.withState(\.isRecording) {
                    audioStore.send(.stopTapped)
                }
                if speechStore.withState(\.status) == .speaking {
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
            applyAvatarAnimation(isPreparing: audioStore.withState(\.isPreparing))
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
                .map { $0.selection(for: .tts)?.resourceID }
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
        let selection = capabilityStore.withState { $0.selection(for: .tts) }
        let preparedVoiceID = speechStore.withState(\.preparedVoiceID)
        let inventory = speechStore.withState { $0.sessionState?.inventory ?? [] }
        let resolvedVoiceID: String?
        if let selectionID = selection?.resourceID, selectionID.isEmpty == false {
            resolvedVoiceID = selectionID
        } else if let preparedID = preparedVoiceID, preparedID.isEmpty == false {
            resolvedVoiceID = preparedID
        } else {
            resolvedVoiceID = nil
        }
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
