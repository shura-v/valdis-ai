import ComposableArchitecture
import SwiftData
import SwiftUI
#if os(iOS)
    import UIKit
#endif

struct ChatAudioInteractionRenderer: View {
    let store: StoreOf<ChatAudioFeature>
    let speechStore: StoreOf<ChatSpeechFeature>
    @Binding var interaction: ChatInteractionMode
    let conversationId: UUID?

    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>

    @Query private var conversation: [Conversation]
    @State private var speechStatus: ChatSpeechFeature.State.Status
    @State private var speakAmplitude: Double
    @State private var avatarVoiceID: String? = nil
    @State private var avatarGender: AvatarGender = .unknown
    @StateObject private var avatarControl: AvatarControl
    #if os(iOS)
        @State private var idleTimerWasDisabled = false
        @State private var isRecordingActive = false
    #endif

    init(
        store: StoreOf<ChatAudioFeature>,
        speechStore: StoreOf<ChatSpeechFeature>,
        interaction: Binding<ChatInteractionMode>,
        conversationId: UUID?
    ) {
        self.store = store
        self.speechStore = speechStore
        self._interaction = interaction
        self.conversationId = conversationId
        self._speechStatus = State(initialValue: speechStore.withState(\.status))
        self._speakAmplitude = State(initialValue: speechStore.withState(\.currentAmplitude))
        self._avatarControl = StateObject(wrappedValue: AvatarControl())

        if let conversationId {
            _conversation = Query(
                filter: #Predicate { $0.id == conversationId && $0.isDeleted == false }
            )
        } else {
            _conversation = Query(
                filter: #Predicate { _ in false }
            )
        }
    }

    var body: some View {
        ChatAudioInteractionView(
            avatarGender: avatarGender,
            avatarControl: avatarControl,
            isRecording: store.recording.isRecording,
            isPreparing: store.isPreparing,
            errorMessage: store.error,
            conversationState: currentConversationState,
            isAssistantSpeaking: speechStatus == .speaking,
            speakAmplitude: speakAmplitude,
            onToggleRecording: {
                if store.recording.isRecording {
                    store.send(.stopTapped)
                } else {
                    store.send(.recordButtonTapped)
                }
            },
            onStopInference: {
                chatRootStore.send(.conversation(.stopActiveInference))
                speechStore.send(.stop)
            },
            onCancelTap: {
                interaction = .text
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.send(.onAppear)
            updateAvatarForVoice()
            applyAvatarAnimation(isPreparing: store.withState(\.isPreparing))
            #if os(iOS)
                Task { @MainActor in
                    let app = UIApplication.shared
                    idleTimerWasDisabled = app.isIdleTimerDisabled
                    isRecordingActive = store.withState(\.recording.isRecording)
                    applyIdleTimerState()
                }
            #endif
        }
        .onDisappear {
            store.send(.onDisappear)
            #if os(iOS)
                Task { @MainActor in
                    UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
                }
            #endif
        }
        .onChange(of: currentConversationState) { oldState, newState in
            handleConversationStateChange(oldState: oldState, newState: newState)
        }
        .onReceive(store.publisher.isPreparing.removeDuplicates()) { isPreparing in
            applyAvatarAnimation(isPreparing: isPreparing)
        }
        #if os(iOS)
            .onReceive(store.publisher.recording.map(\.isRecording).removeDuplicates()) { isRecording in
                isRecordingActive = isRecording
                applyIdleTimerState()
            }
        #endif
        .onReceive(speechStore.publisher.status.removeDuplicates()) { status in
            speechStatus = status
            #if os(iOS)
                applyIdleTimerState()
            #endif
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

    private func handleConversationStateChange(
        oldState: ConversationState?,
        newState: ConversationState
    ) {
        guard let conversationId else { return }
        guard oldState == .streaming else { return }
        guard newState == .idle else { return }
        chatRootStore.send(.autoPlayLatestAssistant(conversationId))
    }

    #if os(iOS)
        private func applyIdleTimerState() {
            Task { @MainActor in
                let keepAwake = isRecordingActive || speechStatus != .idle
                UIApplication.shared.isIdleTimerDisabled = keepAwake ? true : idleTimerWasDisabled
            }
        }
    #endif
}
