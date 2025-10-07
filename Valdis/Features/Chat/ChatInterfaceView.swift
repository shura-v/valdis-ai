import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject var assistantService: AssistantService
    @State private var draft: String = ""
    @FocusState private var composerIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if assistantService.activeConversationId != nil {
                GeometryReader { geometry in
                    ChatConversationView(
                        messages: assistantService.messages,
                        assistantState: assistantService.state,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height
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
                text: $draft,
                isResponding: isResponding,
                canSend: canSendDraft,
                canCancel: canCancel,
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
        .onAppear {
            composerIsFocused = true
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func sendMessage() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        assistantService.sendText(trimmed)
        draft = ""
        composerIsFocused = true
    }

    private func cancelResponse() {
        assistantService.cancel()
        composerIsFocused = true
    }

    private var canSendDraft: Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        switch assistantService.state {
        case .idle, .error:
            return true
        case .speaking, .cancelling:
            return false
        }
    }

    private var isResponding: Bool {
        switch assistantService.state {
        case .speaking, .cancelling:
            return true
        case .idle, .error:
            return false
        }
    }

    private var canCancel: Bool {
        switch assistantService.state {
        case .speaking:
            return true
        default:
            return false
        }
    }
}
