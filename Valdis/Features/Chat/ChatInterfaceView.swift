import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject var assistantService: AssistantService
    @State var messages: [ChatMessage] = []
    @State var draft: String = ""
    @State var pendingAssistantMessageID: UUID?
    @FocusState var composerIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ChatConversationView(
                    messages: $messages,
                    lastMessageState: messages.last?.state,
                    availableWidth: geometry.size.width,
                    availableHeight: geometry.size.height
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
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
            bootstrapFromCurrentState()
        }
        .onChange(of: assistantService.currentMessage) { _, newMessage in
            handleAssistantMessageChange(newMessage)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
