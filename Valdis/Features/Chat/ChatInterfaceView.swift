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
            ChatConversationView(
                messages: conversationStore.messages,
                assistantState: conversationStore.state,
                conversationState: conversationStore.conversationState,
                assistantStatus: currentAssistantStatus,
                availableWidth: geometry.size.width,
                availableHeight: geometry.size.height,
                onRetry: chatConversationService.retryActiveInference
            )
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
