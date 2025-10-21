import ComposableArchitecture
import SwiftData
import SwiftUI

struct ChatListView: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var chatListService: ChatListService
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>
    @EnvironmentObject private var featureFlags: FeatureFlags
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
        if featureFlags.isChatTCAEnabled {
            ChatListTCARenderer(
                store: chatRootStore,
                onSidebarClose: onSidebarClose
            )
        } else {
            legacyBody
        }
    }

    @ViewBuilder
    private var legacyBody: some View {
        Group {
            if conversations.isEmpty {
                legacyLoadingView
            } else {
                legacyListView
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

    private var legacyLoadingView: some View {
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

    private var legacyListView: some View {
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

private struct ChatListTCARenderer: View {
    let store: StoreOf<ChatRootFeature>
    let onSidebarClose: (() -> Void)?

    private static let sortDescriptors: [SortDescriptor<Conversation>] = [
        SortDescriptor(\Conversation.lastActivityAt, order: .reverse),
        SortDescriptor(\Conversation.createdAt, order: .reverse)
    ]

    private static let predicate = #Predicate<Conversation> { !$0.isDeleted }
    @Query(
        filter: ChatListTCARenderer.predicate,
        sort: ChatListTCARenderer.sortDescriptors
    ) private var conversations: [Conversation]
    @State private var renamingConversation: ConversationPresentation?
    @State private var deletingConversation: ConversationPresentation?
    @State private var selection: UUID?

    var body: some View {
        let listStore = store.scope(state: \.list, action: \.list)
        let conversationStore = store.scope(state: \.conversation, action: \.conversation)

        Group {
            if conversations.isEmpty {
                loadingView(listStore: listStore)
            } else {
                listView(
                    conversations: conversations,
                    listStore: listStore,
                    conversationStore: conversationStore
                )
            }
        }
        .task { _ = listStore.send(.onAppear) }
        .sheet(item: $renamingConversation, onDismiss: { renamingConversation = nil }) { presentation in
            RenameConversationSheet(initialTitle: presentation.title ?? "") { newTitle in
                listStore.send(.renameConfirmed(id: presentation.id, title: newTitle))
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
                listStore.send(.deleteConfirmed(id: presentation.id))
                deletingConversation = nil
            }
        } message: { _ in
            Text("This will remove the chat and its messages.")
        }
    }

    @ViewBuilder
    private func loadingView(
        listStore: StoreOf<ChatListFeature>
    ) -> some View {
        let status = listStore.withState(\.status)

        VStack(alignment: .center, spacing: 8) {
            switch status {
            case .loading:
                loadingState
            case let .error(message):
                errorState(message: message, listStore: listStore)
            case .idle:
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private func listView(
        conversations: [Conversation],
        listStore: StoreOf<ChatListFeature>,
        conversationStore: StoreOf<ChatConversationFeature>
    ) -> some View {
        let status = listStore.withState(\.status)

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
                selection = conversationStore.withState(\.activeConversationId)
            }
            .onChange(of: selection) { _, newValue in
                let activeConversationId = conversationStore.withState(\.activeConversationId)
                guard newValue != activeConversationId else { return }
                conversationStore.send(.setActiveConversation(newValue))
                #if os(iOS)
                    if newValue != nil {
                        onSidebarClose?()
                    }
                #endif
            }
            .onReceive(
                conversationStore.publisher
                    .map(\.activeConversationId)
                    .removeDuplicates()
            ) { newValue in
                if selection != newValue {
                    selection = newValue
                }
            }
            .overlay(alignment: .top) {
                if shouldShowLoadingOverlay(status: status) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .padding(.top, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.ultraThinMaterial)
                }
            }
    }

    private func shouldShowLoadingOverlay(
        status: ChatListFeature.State.Status
    ) -> Bool {
        if case .loading = status, conversations.isEmpty == false {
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

    private func errorState(
        message: String,
        listStore: StoreOf<ChatListFeature>
    ) -> some View {
        Group {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)

            Button("Retry") {
                listStore.send(.reload)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
