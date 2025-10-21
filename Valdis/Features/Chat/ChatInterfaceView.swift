import ComposableArchitecture
import SwiftData
import SwiftUI

enum ChatAudioInteraction {
    case text
    case audio
}

struct ChatInterfaceView: View {
    @Binding var interaction: ChatAudioInteraction
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService
    @EnvironmentObject private var realtimeConnection: RealtimeServerConnectionContext
    @EnvironmentObject private var featureFlags: FeatureFlags
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>

    var body: some View {
        contentView
            .onChange(of: realtimeConnection.status) { _, newStatus in
                if newStatus == .connected {
                    chatListService.loadConversationListIfNeeded()
                    chatConversationService.requestHistoryForCurrentConversation(shouldFlush: true)
                }
            }
    }

    @ViewBuilder
    private var contentView: some View {
        Group {
            if featureFlags.isChatTCAEnabled {
                ChatInterfaceTCARenderer(
                    interaction: $interaction,
                    store: chatRootStore
                )
            } else {
                legacyContentView
            }
        }
    }

    @ViewBuilder
    private var legacyContentView: some View {
        switch interaction {
        case .text:
            textInteractionView
        case .audio:
            audioInteractionView
        }
    }

    private var textInteractionView: some View {
        VStack(spacing: 0) {
            let hasActiveConversation = chatConversationService.currentConversationId != nil
            if hasActiveConversation {
                conversationContent
            }
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ComposerContainer(interaction: $interaction)
                .ignoresSafeArea(edges: .bottom)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    
    private var audioInteractionView: some View {
        ZStack {
            Text("Audio chat")
                .font(.title2)
                .fontWeight(.semibold)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var conversationContent: some View {
        GeometryReader { geometry in
            Group {
                if let conversationId = chatConversationService.currentConversationId {
                    ChatConversationDataView(
                        conversationId: conversationId,
                        assistantState: chatConversationService.state,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
                        onRetry: chatConversationService.retryActiveInference
                    )
                } else {
                    EmptyView()
                }
            }
        }
    }

    private var composer: some View {
        ComposerContainer(interaction: $interaction)
            .frame(maxWidth: .infinity, alignment: .bottom)
            .ignoresSafeArea(edges: .bottom)
    }

}

private struct ChatInterfaceTCARenderer: View {
    @Binding var interaction: ChatAudioInteraction
    let store: StoreOf<ChatRootFeature>

    @EnvironmentObject private var composerStore: ChatConversationService.ComposerStore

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

        return VStack(spacing: 0) {
            if let conversationId = activeConversationId {
                let mode = conversationStore.withState(\.mode)
                GeometryReader { geometry in
                    ChatConversationTCARenderer(
                        conversationId: conversationId,
                        mode: mode,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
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
        ZStack {
            Text("Audio chat")
                .font(.title2)
                .fontWeight(.semibold)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ChatComposerTCARenderer: View {
    let store: StoreOf<ChatConversationFeature>
    @Binding var interaction: ChatAudioInteraction

    @EnvironmentObject private var composerStore: ChatConversationService.ComposerStore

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
    let mode: ChatConversationFeature.State.Mode
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: () -> Void

    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]

    init(
        conversationId: UUID,
        mode: ChatConversationFeature.State.Mode,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        onRetry: @escaping () -> Void
    ) {
        self.conversationId = conversationId
        self.mode = mode
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.onRetry = onRetry
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: [
                SortDescriptor(\.seq, order: .forward),
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
        let snapshots = messages.map { $0.toSnapshot() }

        ChatConversationView(
            messages: snapshots,
            assistantState: mapMode(mode),
            conversationState: conversationState,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            onRetry: onRetry
        )
    }

    private func mapMode(_ mode: ChatConversationFeature.State.Mode) -> ChatConversationService.State {
        switch mode {
        case .idle:
            return .idle
        case .loading:
            return .loading
        case let .error(message):
            return .error(message)
        }
    }
}

private struct ChatConversationDataView: View {
    let conversationId: UUID
    let assistantState: ChatConversationService.State
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: () -> Void

    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]

    init(
        conversationId: UUID,
        assistantState: ChatConversationService.State,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        onRetry: @escaping () -> Void
    ) {
        self.conversationId = conversationId
        self.assistantState = assistantState
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.onRetry = onRetry
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: [
                SortDescriptor(\.seq, order: .forward),
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
        let snapshots = messages.map { $0.toSnapshot() }

        ChatConversationView(
            messages: snapshots,
            assistantState: assistantState,
            conversationState: conversationState,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            onRetry: onRetry
        )
    }
}
