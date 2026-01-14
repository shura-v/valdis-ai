import ComposableArchitecture
import SwiftUI

enum ChatInteractionMode: Equatable, Sendable {
    case text
    case audio
}

struct ChatInterfaceView: View {
    @Binding var interaction: ChatInteractionMode
    @EnvironmentObject private var store: StoreOf<ChatRootFeature>

    @EnvironmentObject private var composerStore: ChatComposerDraftStore

    var body: some View {
        content
            .task { _ = store.send(.onAppear) }
            .onDisappear { store.send(.onDisappear) }
    }

    @ViewBuilder
    private var content: some View {
        switch interaction {
        case .text:
            textInteractionView
        case .audio:
            audioInteractionView
        }
    }

    private var textInteractionView: some View {
        let conversationStore = store.scope(state: \.conversation, action: \.conversation)
        let activeConversationId = conversationStore.withState(\.activeConversationId)
        let speechStore = store.scope(state: \.speech, action: \.speech)
        let audioStore = self.audioStore

        return VStack(spacing: 12) {
            if let conversationId = activeConversationId {
                let errorMessage = conversationStore.withState(\.presentedError)
                let isAwaitingResponse = conversationStore.withState { state in
                    guard state.activeConversationId == conversationId else { return false }
                    return state.isSending
                }
                let historyPhase = conversationStore.withState(\.historyPhase)
                let allowRetryAction = conversationStore.withState { state -> Bool in
                    guard state.activeConversationId != nil else { return false }
                    guard state.historyPhase == .idle else { return false }
                    guard state.isFlushInFlight == false else { return false }
                    return state.provider != nil
                }
                let editingMessageId = conversationStore.withState(\.editingMessageId)
                let speechStore = store.scope(state: \.speech, action: \.speech)
                GeometryReader { geometry in
                    ChatConversationTCARenderer(
                        conversationId: conversationId,
                        errorMessage: errorMessage,
                        isAwaitingResponse: isAwaitingResponse,
                        availableWidth: geometry.size.width,
                        allowRetryAction: allowRetryAction,
                        onRetry: { conversationStore.send(.retryActiveInference) },
                        speechStore: speechStore,
                        audioStore: audioStore,
                        interaction: interaction,
                        editingMessageId: editingMessageId,
                        onEdit: { message in
                            guard editingMessageId == nil else { return }
                            let draftBackup = composerStore.draft(for: conversationId)
                            composerStore.setDraft(message.text, for: conversationId)
                            conversationStore.send(
                                .beginEdit(messageId: message.id, draftBackup: draftBackup)
                            )
                        },
                        historyPhase: historyPhase,
                        onConversationStateChange: makeAutoPlayHandler(conversationId: conversationId)
                    )
                }
            }
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ChatComposerTCARenderer(
                store: conversationStore,
                interaction: $interaction,
                audioStore: audioStore,
                speechStore: speechStore,
                conversationId: activeConversationId
            )
            .ignoresSafeArea(edges: .bottom)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var audioInteractionView: some View {
        let conversationId = store.withState { $0.conversation.activeConversationId }
        let speechStore = store.scope(state: \.speech, action: \.speech)
        return ChatAudioInteractionRenderer(
            store: audioStore,
            speechStore: speechStore,
            interaction: $interaction,
            conversationId: conversationId,
            onConversationStateChange: makeAutoPlayHandler(conversationId: conversationId)
        )
    }
}

private extension ChatInterfaceView {
    private var audioStore: StoreOf<ChatAudioFeature> {
        store.scope(state: \.audio, action: \.audio)
    }

    private func makeAutoPlayHandler(
        conversationId: UUID?
    ) -> (ConversationState, ConversationState) -> Void {
        { oldState, newState in
            guard let conversationId else { return }
            guard oldState == .streaming, newState == .idle else { return }
            let shouldAutoPlay = audioStore.withState(\.recording.isRecording)
                || store.withState(\.interaction) == .audio
            guard shouldAutoPlay else { return }
            store.send(.autoPlayLatestAssistant(conversationId))
        }
    }
}
