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
                        speechStore: speechStore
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
        ChatAudioInteractionRenderer(
            store: audioStore,
            interaction: $interaction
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
    @Binding var interaction: ChatAudioInteraction

    var body: some View {
        ChatAudioInteractionView(
            transcript: store.previewText,
            isTranscriptFinal: false,
            isRecording: store.recording.isRecording,
            isPreparing: store.isPreparing,
            errorMessage: store.error,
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
        speechStore: StoreOf<ChatSpeechFeature>
    ) {
        self.conversationId = conversationId
        self.errorMessage = errorMessage
        self.isAwaitingResponse = isAwaitingResponse
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.allowRetryAction = allowRetryAction
        self.onRetry = onRetry
        self.speechStore = speechStore
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: Self.durableSortDescriptors
        )
        _tempMessages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: [
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
        let snapshots = Self.merge(
            durable: messages.map { $0.toSnapshot() },
            temps: tempMessages.map { $0.toSnapshot() }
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
            state.activeMessageID == messageID && state.status != .idle
        }
    }

    private func toggleSpeech(_ message: MessageSnapshot) {
        guard message.role == .assistant else { return }
        let speaking = isSpeaking(message.id)
        if speaking {
            speechStore.send(.stop)
        } else {
            speechStore.send(.playMessage(message.id, message.text))
        }
    }

    private static func merge(
        durable: [MessageSnapshot],
        temps: [TempMessageSnapshot]
    ) -> [MessageSnapshot] {
        var merged: [UUID: MessageSnapshot] = [:]
        merged.reserveCapacity(durable.count + temps.count)

        for message in durable {
            merged[message.id] = message
        }

        for temp in temps {
            let existing = merged[temp.id]
            let seq = existing?.seq ?? 0
            let isDeleted = existing?.isDeleted ?? false
            merged[temp.id] = temp.toMessageSnapshot(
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

    private static let durableSortDescriptors: [SortDescriptor<Message>] = [
        SortDescriptor(\.updatedAt, order: .forward),
        SortDescriptor(\.createdAt, order: .forward),
        SortDescriptor(\.seq, order: .forward),
        SortDescriptor(\.id, order: .forward)
    ]
}
