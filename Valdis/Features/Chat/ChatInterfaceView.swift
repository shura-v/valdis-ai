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
                        interaction: .text,
                        editingMessageId: editingMessageId,
                        onEdit: { message in
                            guard editingMessageId == nil else { return }
                            let draftBackup = composerStore.draft(for: conversationId)
                            composerStore.setDraft(message.text, for: conversationId)
                            conversationStore.send(
                                .beginEdit(messageId: message.id, draftBackup: draftBackup)
                            )
                        },
                        historyPhase: historyPhase
                    )
                }
            }
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ChatComposerTCARenderer(
                store: conversationStore,
                interaction: $interaction,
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
            conversationId: conversationId
        )
    }
}

private extension ChatInterfaceView {
    private var audioStore: StoreOf<ChatAudioFeature> {
        store.scope(state: \.audio, action: \.audio)
    }
}
