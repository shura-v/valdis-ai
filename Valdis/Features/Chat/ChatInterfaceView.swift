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
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore
    @EnvironmentObject private var conversationListStore: ChatListService.ConversationListStore
    @EnvironmentObject private var realtimeConnection: RealtimeServerConnectionContext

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
            switch interaction {
            case .text:
                textInteractionView
            case .audio:
                audioInteractionView
            }
        }
    }

    private var textInteractionView: some View {
        VStack(spacing: 0) {
            let hasActiveConversation = conversationStore.currentConversationId != nil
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
                if let conversationId = conversationStore.currentConversationId {
                    ChatConversationDataView(
                        conversationId: conversationId,
                        assistantState: conversationStore.state,
                        assistantStatus: currentAssistantStatus,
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

    private var currentAssistantStatus: ChatListService.ConversationSummary.UIState {
        if let id = conversationStore.currentConversationId,
            let summary = conversationListStore.conversations.first(where: { $0.id == id })
        {
            return summary.state
        }

        return .idle
    }
}

private struct ChatConversationDataView: View {
    let conversationId: UUID
    let assistantState: ChatConversationService.State
    let assistantStatus: ChatListService.ConversationSummary.UIState
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let onRetry: () -> Void

    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]

    init(
        conversationId: UUID,
        assistantState: ChatConversationService.State,
        assistantStatus: ChatListService.ConversationSummary.UIState,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        onRetry: @escaping () -> Void
    ) {
        self.conversationId = conversationId
        self.assistantState = assistantState
        self.assistantStatus = assistantStatus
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
            assistantStatus: assistantStatus,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            onRetry: onRetry
        )
    }
}
