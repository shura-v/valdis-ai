import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject var assistantService: AssistantService
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var drafts: [DraftKey: String] = [:]
    @FocusState var composerIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if assistantService.currentConversationId != nil {
                GeometryReader { geometry in
                    ChatConversationView(
                        messages: assistantService.messages,
                        assistantState: assistantService.state,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
                        onRetry: { message in
                            assistantService.retry(assistantMessageId: message.id)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
        .safeAreaInset(edge: .bottom) {
            ChatComposerView(
                text: draftBinding,
                isResponding: assistantService.isResponding,
                isAwaitingResponse: assistantService.isAwaitingResponse,
                canSend: canSendDraft,
                canCancel: assistantService.canCancel,
                onSend: sendMessage,
                onCancel: cancelResponse,
                focus: $composerIsFocused
            )
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            #if os(macOS)
                .padding(.bottom, 24)
            #endif
        }
        .onAppear { composerIsFocused = true }
        .scrollDismissesKeyboard(.interactively)
        .if(shouldShowTitle) { view in
            view.navigationTitle(assistantService.currentConversationTitle)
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

    private var canSendDraft: Bool {
        let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return assistantService.isResponding == false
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
        if let id = assistantService.currentConversationId {
            return .existing(id)
        }
        return .newConversation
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
