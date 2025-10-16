import SwiftUI

struct ChatComposerView: View {
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore
    @Binding var text: String
    @Binding var interaction: ChatAudioInteraction
    @Environment(\.colorScheme) private var colorScheme

    var canSend: Bool
    var onSend: () -> Void

    @FocusState private var isFocused: Bool

    private func sendTapped() {
        #if os(iOS)
            isFocused = false
        #endif
        onSend()
    }

    var body: some View {
        VStack(spacing: spacing) {
            MultilineTextInput(
                text: $text,
                onSend: sendTapped
            )
            .focused($isFocused)

            HStack(spacing: 8) {
                audioInteractionButton
                Spacer(minLength: 0)
                sendButton
            }
        }
        .appComposerPadding()
        .appComposerMaxWidth()
        .appComposerBackground()
        .cornerRadius(16)
    }

    private var spacing: CGFloat {
        #if os(macOS)
            4
        #else
            0
        #endif
    }

    private var audioInteractionButton: some View {
        ChatAudioInteractionToggleButton(interaction: $interaction)
            .controlSize(.extraLarge)
            .buttonStyle(.bordered)
    }

    private var sendButton: some View {
        Button(action: sendTapped) {
            Image(systemName: "arrow.up")
        }
        .controlSize(.extraLarge)
        .buttonBorderShape(.circle)
        .disabled(!canSend)
        .buttonStyle(.borderedProminent)
    }
}
