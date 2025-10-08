import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject var assistantService: AssistantService
    @State var draft: String = ""
    @FocusState var composerIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if assistantService.currentConversationId != nil {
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
                isResponding: assistantService.isResponding,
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
    }

    private var canSendDraft: Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return assistantService.isResponding == false
    }
}
