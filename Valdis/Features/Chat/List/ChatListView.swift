import ComposableArchitecture
import SwiftData
import SwiftUI

struct ChatListView: View {
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>

    /// Callback для закрытия sidebar на iOS (опциональный)
    let onSidebarClose: (() -> Void)?

    init(onSidebarClose: (() -> Void)? = nil) {
        self.onSidebarClose = onSidebarClose
    }

    var body: some View {
        ChatListTCARenderer(
            store: chatRootStore,
            onSidebarClose: onSidebarClose
        )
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

    private static let tempSortDescriptors: [SortDescriptor<TempConversation>] = [
        SortDescriptor(\TempConversation.lastActivityAt, order: .reverse),
        SortDescriptor(\TempConversation.createdAt, order: .reverse),
        SortDescriptor(\TempConversation.id, order: .forward)
    ]

    private static let predicate = #Predicate<Conversation> { !$0.isSoftDeleted }
    @Query(
        filter: ChatListTCARenderer.predicate,
        sort: ChatListTCARenderer.sortDescriptors
    ) private var conversations: [Conversation]
    @Query(sort: ChatListTCARenderer.tempSortDescriptors)
    private var tempConversations: [TempConversation]
    @State private var renamingConversation: ConversationPresentation?
    @State private var deletingConversation: ConversationPresentation?
    @State private var selection: UUID?
    @State private var regeneratingTitleIds: Set<UUID> = []
    @State private var isTransportBlocked = false
    @State private var listStatus: ChatListFeature.State.Status = .idle
    @State private var isManualTransportRetryInFlight = false

    var body: some View {
        let listStore = store.scope(state: \.list, action: \.list)
        let conversationStore = store.scope(state: \.conversation, action: \.conversation)

        ZStack(alignment: .bottom) {
            VStack(spacing: 12) {
                if isTransportBlocked {
                    ManualRetryBanner(
                        message: chatListTransportRetryPrompt,
                        isRetrying: isManualTransportRetryInFlight,
                        action: { listStore.send(.retryTransport) }
                    )
                }

                Group {
                    if mergedSnapshots.isEmpty {
                        loadingView(listStore: listStore)
                    } else {
                        listView(
                            conversations: mergedSnapshots,
                            listStore: listStore,
                            conversationStore: conversationStore
                        )
                    }
                }
            }

            if case let .error(message) = listStatus {
                ChatBannerView(message: message, isError: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .scale(scale: 0.9).combined(with: .opacity)
                        )
                    )
                    .animation(
                        .spring(response: 0.45, dampingFraction: 0.75),
                        value: listStatus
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
        VStack(alignment: .center, spacing: 8) {
            emptyState(listStore: listStore)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private func listView(
        conversations: [ConversationSnapshot],
        listStore: StoreOf<ChatListFeature>,
        conversationStore: StoreOf<ChatConversationFeature>
    ) -> some View {
        List(selection: $selection) {
            let disableAll = regeneratingTitleIds.isEmpty == false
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
                    },
                    onUpdateTitle: {
                        listStore.send(.regenerateTitle(id: conversation.id))
                    },
                    isTitleUpdateDisabled: disableAll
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
        .onReceive(
            listStore.publisher
                .map(\.regeneratingTitleIds)
                .removeDuplicates()
        ) { regeneratingTitleIds = $0 }
        .onReceive(
            listStore.publisher
                .map(\.isTransportBlocked)
                .removeDuplicates()
        ) { isTransportBlocked = $0 }
        .onReceive(
            listStore.publisher
                .map(\.status)
                .removeDuplicates()
        ) { listStatus = $0 }
        .onReceive(
            listStore.publisher
                .map(\.isManualTransportRetryInFlight)
                .removeDuplicates()
        ) { isManualTransportRetryInFlight = $0 }
    }

    private var mergedSnapshots: [ConversationSnapshot] {
        StorageConversationsClient.mergeConversations(
            durable: conversations.map { $0.toSnapshot() },
            temps: tempConversations.map { $0.toSnapshot() }
        )
    }

    private func emptyState(
        listStore: StoreOf<ChatListFeature>
    ) -> some View {
        VStack(spacing: 12) {
            Text("No chats yet")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)

            Text("Start a conversation or refresh the list to sync existing chats.")
                .multilineTextAlignment(.center)
                .font(.footnote)
                .foregroundStyle(Color.secondary.opacity(0.8))

            Button("Refresh") {
                listStore.send(.reload)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

private let chatListTransportRetryPrompt =
    "Chat list refresh is blocked after the last attempt. Retry once to continue."
