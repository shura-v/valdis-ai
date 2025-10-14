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
        VStack(spacing: 12) {
            MultilineTextInput(
                text: $text,
                onSend: sendTapped
            )
            .focused($isFocused)

            HStack(spacing: 12) {
                Spacer()
                Button(action: sendTapped) {
                    ZStack {
                        Circle()
                            .fill(colorScheme == .dark ? .white : .black)
                            .frame(width: 34, height: 34)

                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                    }
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, ChatStyles.composerPaddingHorizontal)
        .padding(.top, ChatStyles.composerPaddingTop)
        .padding(.bottom, ChatStyles.composerPaddingBottom)
        .modifier(GlassEffectModifier(radius: 20))
        .frame(maxWidth: ChatStyles.composerMaxWidth)
    }
}

struct GlassEffectModifier: ViewModifier {
    var radius: CGFloat
    
    func body(content: Content) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content
                .cornerRadius(radius)
                .background(.thickMaterial, in: .rect(cornerRadius: radius))
        }
    }
}
