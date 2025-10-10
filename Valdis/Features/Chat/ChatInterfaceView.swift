import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject private var assistantService: AssistantService
    @EnvironmentObject private var conversationStore: AssistantService.ConversationStore
    @EnvironmentObject private var conversationListStore: AssistantService.ConversationListStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @FocusState private var composerIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            conversationContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ComposerContainer(
                focus: $composerIsFocused
            )
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            #if os(macOS)
                .padding(.bottom, 16)
            #endif
        }
        .onAppear {
            #if os(macOS)
            composerIsFocused = true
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

    @ViewBuilder
    private var conversationContent: some View {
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
                #if os(iOS)
                .simultaneousGesture(
                    TapGesture().onEnded { dismissComposer() },
                    including: .all
                )
                #endif
            }
        } else {
            Spacer()
                #if os(iOS)
                .contentShape(Rectangle())
                .onTapGesture { dismissComposer() }
                #endif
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

    private func dismissComposer() {
        #if os(macOS)
        composerIsFocused = false
        #endif
        Keyboard.dismiss()
    }
}


private struct ComposerContainer: View {
    @EnvironmentObject private var assistantService: AssistantService
    @EnvironmentObject private var composerStore: AssistantService.ComposerStore
    @EnvironmentObject private var conversationStore: AssistantService.ConversationStore

    var focus: FocusState<Bool>.Binding

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            isResponding: composerStore.isResponding,
            isAwaitingResponse: composerStore.isAwaitingResponse,
            canSend: canSend,
            canCancel: composerStore.canCancel,
            onSend: sendMessage,
            onCancel: cancelResponse,
            focus: focus
        )
    }

    private var canSend: Bool {
        let trimmed = draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return composerStore.isResponding == false
    }

    private var draftBinding: Binding<String> {
        composerStore.binding(for: conversationStore.currentConversationId)
    }

    private func sendMessage() {
        let trimmed = draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        assistantService.sendText(trimmed)
        composerStore.clearDraft(for: conversationStore.currentConversationId)
        #if os(iOS)
        Keyboard.dismiss()
        #else
        focus.wrappedValue = true
        #endif
    }

    private func cancelResponse() {
        assistantService.cancel()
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
