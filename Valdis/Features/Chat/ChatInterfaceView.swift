import ComposableArchitecture
import SwiftUI

enum ChatSurface: Equatable, Sendable {
    case messages
    case avatar
}

struct ChatInterfaceView: View {
    @Binding var surface: ChatSurface
    @EnvironmentObject private var store: StoreOf<ChatRootFeature>

    var body: some View {
        content
            .task { _ = store.send(.onAppear) }
            .onDisappear { store.send(.onDisappear) }
    }

    @ViewBuilder
    private var content: some View {
        switch surface {
        case .messages:
            messagesSurfaceView
        case .avatar:
            avatarSurfaceView
        }
    }

    private var messagesSurfaceView: some View {
        let conversationStore = store.scope(state: \.conversation, action: \.conversation)
        let draftStore = store.scope(state: \.draftSession, action: \.draftSession)
        let attachmentIntakeStore = store.scope(state: \.attachmentIntake, action: \.attachmentIntake)
        let activeConversationId = conversationStore.activeConversationId
        /// TTS playback state/actions.
        let speechStore = store.scope(state: \.speech, action: \.speech)
        let audioStore = self.audioStore

        return VStack(spacing: 12) {
            if let conversationId = activeConversationId {
                let errorMessage = conversationStore.presentedError
                let presentedAppError = conversationStore.presentedAppError
                let activeProvider = conversationStore.sessionState?.provider
                let isAwaitingResponse = {
                    let state = conversationStore.state
                    guard state.activeConversationId == conversationId else { return false }
                    return state.isSending
                }()
                let historyPhase = conversationStore.historyPhase
                let isSessionConnected = conversationStore.isSessionConnected
                let activeToolDisplayNames = conversationStore.activeToolDisplayNames
                let allowRetryAction = { () -> Bool in
                    let state = conversationStore.state
                    guard state.activeConversationId != nil else { return false }
                    guard state.historyPhase == .idle else { return false }
                    guard state.isFlushInFlight == false else { return false }
                    return state.provider != nil
                }()
                let editingMessageId = conversationStore.editingMessageId
                let isEditEnabled = conversationStore.editSubmissionPhase == .idle
                let speechStore = store.scope(state: \.speech, action: \.speech)
                GeometryReader { geometry in
                    ChatConversationTCARenderer(
                        conversationId: conversationId,
                        errorMessage: errorMessage,
                        presentedAppError: presentedAppError,
                        provider: activeProvider,
                        isAwaitingResponse: isAwaitingResponse,
                        isSessionConnected: isSessionConnected,
                        availableWidth: geometry.size.width,
                        allowRetryAction: allowRetryAction,
                        onRetry: { conversationStore.send(.retryActiveInference) },
                        speechStore: speechStore,
                        audioStore: audioStore,
                        surface: surface,
                        editingMessageId: editingMessageId,
                        isEditEnabled: isEditEnabled,
                        onEdit: { message in
                            conversationStore.send(
                                .beginEdit(
                                    messageId: message.id,
                                    draftBackup: draftStore.currentDraft,
                                    draft: message.text,
                                    attachmentIDs: message.attachmentIDs
                                )
                            )
                        },
                        historyPhase: historyPhase,
                        activeToolDisplayNames: activeToolDisplayNames
                    )
                }
            } else {
                let speechState = (speechStore.status, speechStore.errorMessage)
                let isAssistantSpeaking = speechState.0 == .speaking
                let audioError = audioStore.error
                let speechError = speechState.1
                let audioStatusMessage = audioStore.microphoneStatusMessage
                let isAudioStarting = audioStore.isStarting
                let isAudioStopping = audioStore.isStopping
                let isAudioRecording = audioStore.isRecording
                GeometryReader { geometry in
                    ChatConversationView(
                        conversationId: IdGenerator.null,
                        messages: [],
                        messageAttachmentPreviewItemsByMessageID: [:],
                        bannerMessage: nil,
                        errorMessage: nil,
                        conversationAppErrorCode: nil,
                        conversationState: .idle,
                        isAwaitingResponse: false,
                        isSessionConnected: false,
                        availableWidth: geometry.size.width,
                        canRetry: false,
                        onRetry: {},
                        isSpeaking: { _ in false },
                        onSpeechToggle: { _ in },
                        editingMessageId: nil,
                        isEditEnabled: false,
                        onEdit: { _ in },
                        historyPhase: .idle,
                        audioErrorMessage: audioError ?? speechError,
                        audioStatusMessage: audioStatusMessage,
                        isAudioStarting: isAudioStarting,
                        isAudioStopping: isAudioStopping,
                        isAudioRecording: isAudioRecording,
                        isAssistantSpeaking: isAssistantSpeaking,
                        onDismissAudioError: {
                            if audioError != nil {
                                audioStore.send(.dismissError)
                            } else if speechError != nil {
                                speechStore.send(.dismissError)
                            }
                        },
                        activeToolDisplayNames: []
                    )
                }
            }
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ChatComposerTCARenderer(
                conversationStore: conversationStore,
                draftStore: draftStore,
                attachmentIntakeStore: attachmentIntakeStore,
                interaction: $surface,
                audioStore: audioStore,
                speechStore: speechStore,
                conversationId: activeConversationId,
                onStopInference: { store.send(.stopInferenceTapped) },
                onToggleMute: { store.send(.togglePauseTapped) }
            )
            #if os(iOS)
                .ignoresSafeArea(.container, edges: .bottom)
            #endif
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var avatarSurfaceView: some View {
        let conversationId = store.conversation.activeConversationId
        let speechStore = store.scope(state: \.speech, action: \.speech)
        return ChatAvatarSurfaceRenderer(
            audioStore: audioStore,
            speechStore: speechStore,
            surface: $surface,
            conversationId: conversationId,
            onStopInference: { store.send(.stopInferenceTapped) },
            onToggleMute: { store.send(.togglePauseTapped) }
        )
    }
}

private extension ChatInterfaceView {
    /// STT recording/transcription state/actions.
    private var audioStore: StoreOf<ChatAudioFeature> {
        store.scope(state: \.audio, action: \.audio)
    }

}
