import SwiftUI

struct ChatComposerView: View {
    @Binding var text: String
    var canSend: Bool
    var onSend: () -> Void
    @FocusState private var isFocused: Bool

    @Environment(\.colorScheme) private var colorScheme

    private func sendTapped() {
        #if os(iOS)
            isFocused = false
        #endif
        onSend()
    }

    var body: some View {
        VStack(spacing: 4) {
            MultilineTextInput(
                text: $text,
                onSend: sendTapped
            )
            .focused($isFocused)

            HStack {
                Spacer()
                
                Button(action: sendTapped) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                }
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .disabled(!canSend)
                .modifier(GlassButton())
            }
        }
        .padding(.horizontal, ChatStyles.composerPaddingHorizontal)
        .padding(.top, ChatStyles.composerPaddingTop)
        .padding(.bottom, ChatStyles.composerPaddingBottom)
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .frame(maxWidth: ChatStyles.composerMaxWidth)
    }
}
