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
            .onReceive(audioFallbackPublisher) { fallbackInteraction in
                guard let fallbackInteraction, interaction != fallbackInteraction else { return }
                interaction = fallbackInteraction
                audioStore.send(.interactionFallbackHandled)
            }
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
        let fallback = audioStore.withState(\.autoStart.fallback)

        return VStack(spacing: 12) {
            if let fallback {
                ChatAudioFallbackBanner(
                    fallback: fallback,
                    onDismiss: {
                        audioStore.send(.autoStartFallbackDismissed)
                    },
                    onCTATap: {
                        switch fallback.cta {
                        case .openSettings:
                            audioStore.send(.openSettingsButtonTapped)
                            audioStore.send(.autoStartFallbackDismissed)
                        case .retryAudio:
                            audioStore.send(.autoStartFallbackDismissed)
                            interaction = .audio
                        }
                    }
                )
                .padding(.horizontal, 24)
            }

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
                    return state.activeProvider != nil
                }
                GeometryReader { geometry in
                    ChatConversationTCARenderer(
                        conversationId: conversationId,
                        errorMessage: errorMessage,
                        isAwaitingResponse: isAwaitingResponse,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
                        allowRetryAction: allowRetryAction,
                        onRetry: { conversationStore.send(.retryActiveInference) }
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
        let transcript = audioStore.withState(\.transcript.text)
        let isRecording = audioStore.withState(\.isRecording)
        let isTranscriptFinal = audioStore.withState(\.transcript.isFinal)
        let isPreparing = audioStore.withState(\.isPreparing)
        let isAutoStarting = audioStore.withState(\.autoStart.isAutoStarting)

        return ChatAudioInteractionView(
            transcript: transcript,
            isTranscriptFinal: isTranscriptFinal,
            isRecording: isRecording,
            isPreparing: isPreparing,
            isAutoStarting: isAutoStarting,
            onToggleRecording: {
                if audioStore.withState(\.isRecording) {
                    audioStore.send(.stopTapped)
                } else {
                    audioStore.send(.recordButtonTapped())
                }
            },
            onCancelTap: {
                audioStore.send(.cancelTapped)
                interaction = .text
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            audioStore.send(.onAppear)
        }
        .onDisappear {
            audioStore.send(.onDisappear)
        }
    }
}

private extension ChatInterfaceTCARenderer {
    private var audioStore: StoreOf<ChatAudioFeature> {
        store.scope(state: \.audio, action: \.audio)
    }

    private var audioFallbackPublisher: AnyPublisher<ChatAudioInteraction?, Never> {
        audioStore.publisher
            .map(\.autoStart.pendingInteractionFallback)
            .removeDuplicates()
            .eraseToAnyPublisher()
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

private struct ChatConversationTCARenderer: View {
    let conversationId: UUID
    let errorMessage: String?
    let isAwaitingResponse: Bool
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let allowRetryAction: Bool
    let onRetry: () -> Void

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
        onRetry: @escaping () -> Void
    ) {
        self.conversationId = conversationId
        self.errorMessage = errorMessage
        self.isAwaitingResponse = isAwaitingResponse
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.allowRetryAction = allowRetryAction
        self.onRetry = onRetry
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
            onRetry: onRetry
        )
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
