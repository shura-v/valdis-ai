import SwiftUI

enum ChatAudioInteraction {
    case text
    case audio
}

struct ChatInterfaceView: View {
    let interaction: ChatAudioInteraction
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
        switch interaction {
        case .text:
            textInteractionView
        case .audio:
            audioInteractionView
        }
    }

    private var textInteractionView: some View {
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
