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
        list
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

    @ViewBuilder
    private var content: some View {
        let conversations = conversationListStore.conversations

        if conversations.isEmpty {
            switch conversationListStore.state {
            case .loading:
                loadingState
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            case .error(let message):
                errorState(message: message)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            case .idle:
                emptyState
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else {
            ForEach(conversations, id: \.id) { conversation in
                ChatListRow(
                    conversation: conversation,
                    isSelected: conversationStore.currentConversationId == conversation.id,
                    onRename: {
                        renamingConversation = conversation
                    },
                    onDelete: {
                        deletingConversation = conversation
                    }
                )
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .tag(conversation.id)
            }
        }
    }

    private var list: some View {
        List(selection: $selection) {
            content
        }
        .listStyle(.sidebar)
        .environment(
            \.defaultMinListRowHeight,
            0
        )
        .onAppear {
            selection = conversationStore.currentConversationId
        }
        .onChange(of: selection) { newValue in
            guard conversationStore.currentConversationId != newValue else { return }
            chatConversationService.setConversationId(newValue)
#if os(iOS)
            if newValue != nil {
                onSidebarClose?()
            }
#endif
        }
        .onChange(of: conversationStore.currentConversationId) { newValue in
            guard selection != newValue else { return }
            selection = newValue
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
           conversationListStore.conversations.isEmpty == false {
            return true
        }
        return false
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No chats yet")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)

            Text("Start a conversation to see it here")
                .font(.footnote)
                .foregroundStyle(Color.secondary.opacity(0.8))
        }
        .padding(.vertical, 12)
    }

    private var loadingState: some View {
        VStack(alignment: .center, spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
            Text("Loading conversations…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private func errorState(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)

            Button("Retry") {
                chatListService.reloadConversationList()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }
}

private struct ChatListRow: View {
    let conversation: ChatListService.ConversationSummary
    let isSelected: Bool
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text(timestamp)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contextMenu {
            Button(action: onRename) {
                Label("Rename", systemImage: "pencil")
            }

            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var title: String {
        conversation.listDisplayTitle
    }

    private var timestamp: String {
        conversation.lastActivityAt.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var background: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.12))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.clear)
        }
    }
}

private struct RenameConversationSheet: View {
    let initialTitle: String
    let onSubmit: (String?) -> Void

    @State private var title: String
    @FocusState private var isFieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(initialTitle: String, onSubmit: @escaping (String?) -> Void) {
        self.initialTitle = initialTitle
        self.onSubmit = onSubmit
        _title = State(initialValue: initialTitle)
    }

    var body: some View {
        NavigationStack {
            StyledForm {
                Section {
                    TextField("Chat title", text: $title)
                        .focused($isFieldFocused)
                        .submitLabel(.done)
                        .onSubmit(submit)
                }
            }
            .navigationTitle("Rename Chat")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: submit)
                        .disabled(isUnchanged)
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    isFieldFocused = true
                }
            }
        }
    }

    private var isUnchanged: Bool {
        normalized(title) == normalized(initialTitle)
    }

    private func submit() {
        let newValue = normalized(title)
        if normalized(initialTitle) == newValue {
            dismiss()
            return
        }
        onSubmit(newValue)
        dismiss()
    }

    private func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
