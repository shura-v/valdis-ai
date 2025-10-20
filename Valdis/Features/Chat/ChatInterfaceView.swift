import Combine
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

    @State private var hasBootstrapped = false

    var body: some View {
        contentView
            .onAppear(perform: bootstrapIfNeeded)
            .onReceive(chatConversationService.$currentConversationId.removeDuplicates()) { _ in
                chatConversationService.requestHistoryForCurrentConversation(shouldFlush: true)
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

// MARK: - Private Helpers

private extension ChatInterfaceView {
    @MainActor
    func bootstrapIfNeeded() {
        guard hasBootstrapped == false else { return }
        hasBootstrapped = true
        chatListService.loadConversationListIfNeeded()
        chatConversationService.requestHistoryForCurrentConversation(shouldFlush: true)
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
