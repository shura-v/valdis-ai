import SwiftData
import SwiftUI

struct ChatListView: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService
    private static let sortDescriptors: [SortDescriptor<Conversation>] = [
        SortDescriptor(\Conversation.lastActivityAt, order: .reverse),
        SortDescriptor(\Conversation.createdAt, order: .reverse)
    ]

    private static let predicate = #Predicate<Conversation> { !$0.isDeleted }
    @Query(
        filter: ChatListView.predicate,
        sort: ChatListView.sortDescriptors
    ) private var conversations: [Conversation]
    @State private var renamingConversation: ConversationPresentation?
    @State private var deletingConversation: ConversationPresentation?
    @State private var selection: UUID?

    /// Callback для закрытия sidebar на iOS (опциональный)
    let onSidebarClose: (() -> Void)?

    init(onSidebarClose: (() -> Void)? = nil) {
        self.onSidebarClose = onSidebarClose
    }

    var body: some View {
        Group {
            if conversations.isEmpty {
                loadingView
            } else {
                listView
            }
        }
        .task {
            chatListService.loadConversationListIfNeeded()
        }
        .sheet(item: $renamingConversation, onDismiss: { renamingConversation = nil }) { presentation in
            RenameConversationSheet(initialTitle: presentation.title ?? "") { newTitle in
                chatListService.renameConversation(presentation.id, title: newTitle)
            }
        }
        .confirmationDialog(
            "Delete chat?",
            isPresented: Binding(
                get: { deletingConversation != nil },
                set: { if !$0 { deletingConversation = nil } }
            ),
            presenting: deletingConversation
        ) { presentation in
            Button("Delete Chat", role: .destructive) {
                chatListService.deleteConversation(presentation.id)
                deletingConversation = nil
            }
        } message: { _ in
            Text("This will remove the chat and its messages.")
        }
    }

    private var loadingView: some View {
        VStack(alignment: .center, spacing: 8) {
        switch chatListService.state {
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
            ForEach(conversations, id: \.id) { conversation in
                ChatListRow(
                    conversation: conversation,
                    onRename: {
                        renamingConversation = ConversationPresentation(
                            id: conversation.id,
                            title: conversation.title
                        )
                    },
                    onDelete: {
                        deletingConversation = ConversationPresentation(
                            id: conversation.id,
                            title: conversation.title
                        )
                    }
                )
                .listRowSeparator(.hidden, edges: .all)
                .tag(conversation.id)
                .id(conversation.id)
                .contentShape(Rectangle())
                .cornerRadius(8)
            }
        }
        .scrollContentBackground(.hidden)
        #if os(iOS)
        .listStyle(.plain)
        #endif
        .onAppear {
            // Keep List selection in sync with current conversation
            selection = chatConversationService.currentConversationId
        }
        .onChange(of: selection) { _, newValue in
            guard let id = newValue, id != chatConversationService.currentConversationId else { return }
            chatConversationService.setConversationId(id)
            #if os(iOS)
            onSidebarClose?()
            #endif
        }
        .onChange(of: chatConversationService.currentConversationId) { _, newValue in
            if selection != newValue {
                selection = newValue
            }
        }
        .overlay(alignment: .top) {
            if shouldShowLoadingOverlay {
                ProgressView()
                    .progressViewStyle(.circular)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial)
            }
        }
    }

    private var shouldShowLoadingOverlay: Bool {
        if case .loading = chatListService.state,
            conversations.isEmpty == false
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

private struct ConversationPresentation: Identifiable {
    let id: UUID
    var title: String?
}
