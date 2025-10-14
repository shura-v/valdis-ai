import SwiftUI

struct ChatListView: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore
    @EnvironmentObject private var conversationListStore: ChatListService.ConversationListStore
    @State private var renamingConversation: ChatListService.ConversationSummary?
    @State private var deletingConversation: ChatListService.ConversationSummary?
    @State private var selection: UUID?

    /// Callback для закрытия sidebar на iOS (опциональный)
    let onSidebarClose: (() -> Void)?

    init(onSidebarClose: (() -> Void)? = nil) {
        self.onSidebarClose = onSidebarClose
    }

    var body: some View {
        Group {
            if conversationListStore.conversations.isEmpty {
                loadingView
            } else {
                listView
            }
        }
        .task {
            chatListService.loadConversationListIfNeeded()
        }
        .sheet(item: $renamingConversation, onDismiss: { renamingConversation = nil }) { conversation in
            RenameConversationSheet(initialTitle: conversation.title ?? "") { newTitle in
                chatListService.renameConversation(conversation.id, title: newTitle)
            }
        }
        .confirmationDialog(
            "Delete chat?",
            isPresented: Binding(
                get: { deletingConversation != nil },
                set: { if !$0 { deletingConversation = nil } }
            ),
            presenting: deletingConversation
        ) { conversation in
            Button("Delete Chat", role: .destructive) {
                chatListService.deleteConversation(conversation.id)
                deletingConversation = nil
            }
        } message: { conversation in
            Text("This will remove the chat and its messages.")
        }
    }

    private var loadingView: some View {
        VStack(alignment: .center, spacing: 8) {
        switch conversationListStore.state {
            case .loading:
                loadingState
            case .error(let message):
                errorState(message: message)
            case .idle:
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private var listView: some View {
        List(selection: $selection) {
            ForEach(conversationListStore.conversations, id: \.id) { conversation in
                let isSelected = conversationStore.currentConversationId == conversation.id
                ChatListRow(
                    conversation: conversation,
                    isSelected: isSelected,
                    onSelect: {
                        chatConversationService.setConversationId(conversation.id)
                        #if os(iOS)
                        onSidebarClose?()
                        #endif
                    },
                    onRename: {
                        renamingConversation = conversation
                    },
                    onDelete: {
                        deletingConversation = conversation
                    }
                )
                .listRowSeparator(.hidden, edges: .all)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowBackground(Color.clear)
                .tag(conversation.id)
                .id(conversation.id)
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.sidebar)
        .onAppear {
            // Keep List selection in sync with current conversation
            selection = conversationStore.currentConversationId
        }
        .onChange(of: selection) { _, newValue in
            guard let id = newValue, id != conversationStore.currentConversationId else { return }
            chatConversationService.setConversationId(id)
            #if os(iOS)
            onSidebarClose?()
            #endif
        }
        .onChange(of: conversationListStore.conversations.count) { _, _ in
            // Ensure List recalculates rows after data reload
        }
        .overlay(alignment: .top) {
            if shouldShowLoadingOverlay {
                ProgressView()
                    .progressViewStyle(.circular)
                    .padding(.top, 8)
            }
        }
    }

    private var shouldShowLoadingOverlay: Bool {
        if case .loading = conversationListStore.state,
            conversationListStore.conversations.isEmpty == false
        {
            return true
        }
        return false
    }

    private var emptyState: some View {
        Group {
            Text("No chats yet")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)

            Text("Start a conversation to see it here")
                .multilineTextAlignment(.center)
                .font(.footnote)
                .foregroundStyle(Color.secondary.opacity(0.8))
        }
    }

    private var loadingState: some View {
        Group {
            ProgressView()
                .progressViewStyle(.circular)
            Text("Loading conversations…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func errorState(message: String) -> some View {
        Group {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)

            Button("Retry") {
                chatListService.reloadConversationList()
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
