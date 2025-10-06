import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject fileprivate var assistantService: AssistantService
    @State fileprivate var messages: [ChatMessage] = []
    @State fileprivate var draft: String = ""
    @State fileprivate var pendingAssistantMessageID: UUID?
    @FocusState fileprivate var composerIsFocused: Bool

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
            .onChange(of: assistantService.currentText) { newValue in
                updateStreamingAssistantMessage(with: newValue)
            }
            .onChange(of: assistantService.state) { newState in
                handleAssistantStateChange(newState)
            }
        }
    }
}
