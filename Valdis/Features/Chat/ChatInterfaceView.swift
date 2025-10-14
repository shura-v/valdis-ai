import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore
    @EnvironmentObject private var conversationListStore: ChatListService.ConversationListStore
    @EnvironmentObject private var realtimeConnection: RealtimeServerConnectionContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            VStack(spacing: 0) {
                conversationContent
                    .padding(.leading, ChatStyles.conversationPaddingHorizontal)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) {
                ComposerContainer()
                    .frame(maxWidth: .infinity)
                    .ignoresSafeArea(edges: .bottom)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: realtimeConnection.status) { _, newStatus in
            if newStatus == .connected {
                chatListService.loadConversationListIfNeeded()
                chatConversationService.requestHistoryForCurrentConversation(shouldFlush: true)
            }
        }
    }

    @ViewBuilder
    private var conversationContent: some View {
        if conversationStore.currentConversationId != nil {
            GeometryReader { geometry in
                ChatConversationView(
                    messages: conversationStore.messages,
                    assistantState: conversationStore.state,
                    conversationState: conversationStore.conversationState,
                    assistantStatus: currentAssistantStatus,
                    availableWidth: geometry.size.width,
                    availableHeight: geometry.size.height,
                    onRetry: chatConversationService.retryActiveInference
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            Spacer()
        }
    }

    private var currentAssistantStatus: ChatListService.ConversationSummary.UIState {
        if let id = conversationStore.currentConversationId,
           let summary = conversationListStore.conversations.first(where: { $0.id == id }) {
            return summary.state
        }

        return .idle
    }
}
