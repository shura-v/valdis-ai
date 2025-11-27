import Combine
import ComposableArchitecture
import SwiftData
import SwiftUI

enum ChatAudioInteraction: Equatable {
    case text
    case audio
}

struct ChatInterfaceView: View {
    @Binding var interaction: ChatAudioInteraction
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>

    var body: some View {
        ChatInterfaceTCARenderer(
            interaction: $interaction,
            store: chatRootStore
        )
        .onAppear {
            chatRootStore.send(.setInteraction(interaction))
        }
        .onChange(of: interaction) { _, newValue in
            chatRootStore.send(.setInteraction(newValue))
        }
    }

}

private struct ChatInterfaceTCARenderer: View {
    @Binding var interaction: ChatAudioInteraction
    let store: StoreOf<ChatRootFeature>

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
                let allowRetryAction = conversationStore.withState { state -> Bool in
                    guard let active = state.activeConversationId else { return false }
                    guard state.historyPhase == .idle else { return false }
                    guard state.isFlushInFlight == false else { return false }
                    if state.bufferedMessages.values.contains(where: { $0.conversationId == active }) {
                        return true
                    }
                    return state.provider != nil
                }
                let speechStore = store.scope(state: \.speech, action: \.speech)
                GeometryReader { geometry in
                    ChatConversationTCARenderer(
                        conversationId: conversationId,
                        errorMessage: errorMessage,
                        isAwaitingResponse: isAwaitingResponse,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
                        allowRetryAction: allowRetryAction,
                        onRetry: { conversationStore.send(.retryActiveInference) },
                        speechStore: speechStore,
                        interaction: .text
                    )
                }
            }
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ChatComposerTCARenderer(
                store: conversationStore,
                interaction: $interaction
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

private extension ChatInterfaceTCARenderer {
    private var audioStore: StoreOf<ChatAudioFeature> {
        store.scope(state: \.audio, action: \.audio)
    }

}

private struct ChatComposerTCARenderer: View {
    let store: StoreOf<ChatConversationFeature>
    @Binding var interaction: ChatAudioInteraction

    @EnvironmentObject private var composerStore: ChatComposerDraftStore

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            interaction: $interaction,
            onSend: sendMessage
        )
        .appComposerContainerPadding()
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                let activeConversationId = store.withState(\.activeConversationId)
                return composerStore.draft(for: activeConversationId)
            },
            set: {
                let activeConversationId = store.withState(\.activeConversationId)
                composerStore.setDraft($0, for: activeConversationId)
            }
        )
    }

    private func sendMessage() {
        let message = draftBinding.wrappedValue
        store.send(.sendText(message))
        let activeConversationId = store.withState(\.activeConversationId)
        composerStore.clearDraft(for: activeConversationId)
    }
}

private struct ChatAudioInteractionRenderer: View {
    let store: StoreOf<ChatAudioFeature>
    let speechStore: StoreOf<ChatSpeechFeature>
    @Binding var interaction: ChatAudioInteraction
    let conversationId: UUID?

    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>

    @Query private var conversation: [Conversation]
    @State private var speechStatus: ChatSpeechFeature.State.Status

    init(
        store: StoreOf<ChatAudioFeature>,
        speechStore: StoreOf<ChatSpeechFeature>,
        interaction: Binding<ChatAudioInteraction>,
        conversationId: UUID?
    ) {
        self.store = store
        self.speechStore = speechStore
        self._interaction = interaction
        self.conversationId = conversationId
        self._speechStatus = State(initialValue: speechStore.withState(\.status))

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
            isRecording: store.recording.isRecording,
            isPreparing: store.isPreparing,
            errorMessage: store.error,
            conversationState: currentConversationState,
            isAssistantSpeaking: speechStatus == .speaking,
            onToggleRecording: {
                if store.recording.isRecording {
                    store.send(.stopTapped)
                } else {
                    store.send(.recordButtonTapped)
                }
            },
            onCancelTap: {
                interaction = .text
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.send(.onAppear)
        }
        .onDisappear {
            store.send(.onDisappear)
        }
        .onChange(of: currentConversationState) { oldState, newState in
            handleConversationStateChange(oldState: oldState, newState: newState)
        }
        .onReceive(speechStore.publisher.status.removeDuplicates()) { status in
            speechStatus = status
        }
    }

    private var currentConversationState: ConversationState {
        conversation.first?.state ?? .idle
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
}

private struct ChatConversationTCARenderer: View {
    let conversationId: UUID
    let errorMessage: String?
    let isAwaitingResponse: Bool
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let allowRetryAction: Bool
    let onRetry: () -> Void
    let speechStore: StoreOf<ChatSpeechFeature>
    let interaction: ChatAudioInteraction

    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]
    @Query private var tempMessages: [TempMessage]

    init(
        conversationId: UUID,
        errorMessage: String?,
        isAwaitingResponse: Bool,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        allowRetryAction: Bool,
        onRetry: @escaping () -> Void,
        speechStore: StoreOf<ChatSpeechFeature>,
        interaction: ChatAudioInteraction
    ) {
        self.conversationId = conversationId
        self.errorMessage = errorMessage
        self.isAwaitingResponse = isAwaitingResponse
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.allowRetryAction = allowRetryAction
        self.onRetry = onRetry
        self.speechStore = speechStore
        self.interaction = interaction
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: chatMessageSortDescriptors
        )
        _tempMessages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: chatTempMessageSortDescriptors
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
        let snapshots = mergeChatMessages(
            durable: messages,
            temp: tempMessages
        )

        let lastVisibleMessage = snapshots.last { $0.isDeleted == false }
        let isLastUserMessage = lastVisibleMessage?.role == .user
        let allowsPlaceholderRetry: Bool = {
            switch conversationState {
            case .streaming:
                return false
            case .idle, .error:
                return true
            }
        }()
        let canRetry = allowRetryAction && allowsPlaceholderRetry && isLastUserMessage

        ChatConversationView(
            messages: snapshots,
            errorMessage: errorMessage,
            conversationState: conversationState,
            isAwaitingResponse: isAwaitingResponse,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            canRetry: canRetry,
            onRetry: onRetry,
            isSpeaking: isSpeaking(_:),
            onSpeechToggle: toggleSpeech(_:)
        )
    }

    private func isSpeaking(_ messageID: UUID) -> Bool {
        speechStore.withState { state in
            state.playbackKey.messageID == messageID && state.status != .idle
        }
    }

    private func toggleSpeech(_ message: MessageSnapshot) {
        guard message.role == .assistant else { return }
        let speaking = isSpeaking(message.id)
        if speaking {
            speechStore.send(.stop)
        } else {
            let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { return }
            let key = PlaybackKey(
                conversationID: conversationId,
                interaction: interaction,
                messageID: message.id,
                text: trimmed
            )
            speechStore.send(.setPlaybackKey(key))
        }
    }

}

private let chatMessageSortDescriptors: [SortDescriptor<Message>] = [
    SortDescriptor(\.updatedAt, order: .forward),
    SortDescriptor(\.createdAt, order: .forward),
    SortDescriptor(\.seq, order: .forward),
    SortDescriptor(\.id, order: .forward)
]

private let chatTempMessageSortDescriptors: [SortDescriptor<TempMessage>] = [
    SortDescriptor(\.createdAt, order: .forward),
    SortDescriptor(\.id, order: .forward)
]

private func mergeChatMessages(
    durable: [Message],
    temp: [TempMessage]
) -> [MessageSnapshot] {
    var merged: [UUID: MessageSnapshot] = [:]
    merged.reserveCapacity(durable.count + temp.count)

    for message in durable {
        merged[message.id] = message.toSnapshot()
    }

    for tempMessage in temp {
        let snapshot = tempMessage.toSnapshot()
        let existing = merged[snapshot.id]
        let seq = existing?.seq ?? 0
        let isDeleted = existing?.isDeleted ?? false
        merged[snapshot.id] = snapshot.toMessageSnapshot(
            seq: seq,
            isDeleted: isDeleted
        )
    }

    var combined = Array(merged.values)
    combined.sort { lhs, rhs in
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt < rhs.updatedAt
        }

        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }

        if lhs.seq != rhs.seq {
            return lhs.seq < rhs.seq
        }

        return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
    }

    return combined
}
