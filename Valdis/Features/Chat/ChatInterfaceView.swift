import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject var assistantService: AssistantService
    @State var messages: [ChatMessage] = []
    @State var draft: String = ""
    @State var pendingAssistantMessageID: UUID?
    @FocusState var composerIsFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ChatConversationView(
                    messages: messages,
                    assistantState: assistantService.state,
                    status: statusDescriptor(for: assistantService.state),
                    availableWidth: geometry.size.width
                )

                Divider()

                ChatComposerView(
                    text: $draft,
                    isResponding: isResponding,
                    canSend: canSendDraft,
                    canCancel: canCancel,
                    onSend: sendMessage,
                    onCancel: cancelResponse,
                    focus: $composerIsFocused
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ChatBackgroundStyle())
            .onAppear {
                composerIsFocused = true
                bootstrapFromCurrentState()
            }
            .onChange(of: assistantService.currentText) { _, newValue in
                updateStreamingAssistantMessage(with: newValue)
            }
            .onChange(of: assistantService.state) { _, newState in
                handleAssistantStateChange(newState)
            }
        }
    }
}
