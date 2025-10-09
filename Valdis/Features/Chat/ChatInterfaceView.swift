import SwiftUI

struct ChatInterfaceView: View {
    @Environment(\.assistantService) private var assistantService
    @EnvironmentObject private var conversationStore: AssistantService.ConversationStore
    @EnvironmentObject private var conversationListStore: AssistantService.ConversationListStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var drafts: [DraftKey: String] = [:]
    @FocusState var composerIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if conversationStore.currentConversationId != nil {
                GeometryReader { geometry in
                    ChatConversationView(
                        messages: conversationStore.messages,
                        assistantState: conversationStore.state,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
                        onRetry: { message in
                            assistantService.retry(assistantMessageId: message.id)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.trailing, 12)
        .safeAreaInset(edge: .bottom) {
            ComposerContainer(
                text: draftBinding,
                onSend: sendMessage,
                onCancel: cancelResponse,
                focus: $composerIsFocused
            )
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            #if os(macOS)
                .padding(.bottom, 16)
            #endif
        }
        .onAppear { composerIsFocused = true }
        .scrollDismissesKeyboard(.interactively)
        .if(shouldShowTitle) { view in
            view.navigationTitle(currentConversationTitle)
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var shouldShowTitle: Bool {
        #if os(macOS)
        return true
        #else
        return horizontalSizeClass != .compact
        #endif
    }

    private func sendMessage() {
        let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        assistantService.sendText(trimmed)
        setDraft("", for: draftKey)
        composerIsFocused = true
    }

    private func cancelResponse() {
        assistantService.cancel()
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { draft(for: draftKey) },
            set: { setDraft($0, for: draftKey) }
        )
    }

    private var currentDraft: String {
        draft(for: draftKey)
    }

    private var draftKey: DraftKey {
        if let id = conversationStore.currentConversationId {
            return .existing(id)
        }
        return .newConversation
    }

    private var currentConversationTitle: String {
        guard let id = conversationStore.currentConversationId else { return "New chat" }
        return conversationListStore.conversations.first(where: { $0.id == id })?.displayTitle ?? "New chat"
    }

    private func draft(for key: DraftKey) -> String {
        drafts[key] ?? ""
    }

    private func setDraft(_ value: String, for key: DraftKey) {
        if value.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = value
        }
    }

}

private struct ComposerContainer: View {
    @EnvironmentObject private var composerStore: AssistantService.ComposerStore

    @Binding var text: String
    var onSend: () -> Void
    var onCancel: () -> Void
    var focus: FocusState<Bool>.Binding

    var body: some View {
        ChatComposerView(
            text: $text,
            isResponding: composerStore.isResponding,
            isAwaitingResponse: composerStore.isAwaitingResponse,
            canSend: canSend,
            canCancel: composerStore.canCancel,
            onSend: onSend,
            onCancel: onCancel,
            focus: focus
        )
    }

    private var canSend: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return composerStore.isResponding == false
    }
}

extension ChatInterfaceView {
    fileprivate enum DraftKey: Hashable {
        case existing(UUID)
        case newConversation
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
