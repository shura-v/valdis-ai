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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) {
                ComposerContainer()
                    .frame(maxWidth: 960)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    #if os(macOS)
                        .padding(.bottom, 16)
                    #endif
            }
            .scrollDismissesKeyboard(.interactively)
            .if(shouldShowTitle) { view in
                view.navigationTitle(currentConversationTitle)
            }
            #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .onChange(of: realtimeConnection.status) { _, newStatus in
            if newStatus == .idle {
                chatListService.loadConversationListIfNeeded()
                chatConversationService.requestHistoryForCurrentConversation(shouldFlush: true)
            }
        }
        .onChange(of: conversationStore.messages) {
            chatConversationService.sendBufferedMessagesFromBuffer()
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
                    streamingMessageId: conversationStore.streamingAssistantMessageId,
                    availableWidth: geometry.size.width,
                    availableHeight: geometry.size.height
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            Spacer()
        }
    }

    private var shouldShowTitle: Bool {
        #if os(macOS)
            return true
        #else
            return horizontalSizeClass != .compact
        #endif
    }

    private var currentConversationTitle: String {
        guard let id = conversationStore.currentConversationId else { return "New chat" }
        return conversationListStore.conversations.first(where: { $0.id == id })?.displayTitle ?? "New chat"
    }

    private var currentAssistantStatus: ChatListService.ConversationSummary.UIState {
        if let id = conversationStore.currentConversationId,
           let summary = conversationListStore.conversations.first(where: { $0.id == id }) {
            return summary.state
        }

        switch conversationStore.conversationState {
        case .idle:
            return .idle
        case .streaming:
            return .streaming
        case .error(let message):
            return .error(message)
        }
    }
}

private struct ComposerContainer: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var composerStore: ChatConversationService.ComposerStore
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            canSend: canSend,
            onSend: sendMessage
        )
    }

    private var canSend: Bool {
        chatConversationService.isAwaitingConversationAck == false
    }

    private var draftBinding: Binding<String> {
        composerStore.binding(for: conversationStore.currentConversationId)
    }

    private func sendMessage() {
        let currentText = draftBinding.wrappedValue
        chatConversationService.sendText(currentText)
        composerStore.clearDraft(for: conversationStore.currentConversationId)
    }
}

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}
