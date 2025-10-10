import SwiftUI

struct ChatComposerView: View {
    @Binding var text: String
    var isResponding: Bool
    var isAwaitingResponse: Bool
    var canSend: Bool
    var canCancel: Bool
    var onSend: () -> Void
    var onCancel: () -> Void
    var focus: FocusState<Bool>.Binding

    @Environment(\.colorScheme) private var colorScheme

    private func sendTapped() {
        #if os(iOS)
        // Explicitly drop focus on iOS so the field resigns first responder.
        // Reasserting the state on the next run loop prevents UIKit from
        // restoring the responder as the compose view redraws after send.
        focus.wrappedValue = false
        Keyboard.dismiss()
        DispatchQueue.main.async {
            focus.wrappedValue = false
        }
        #endif
        onSend()
    }

    var body: some View {
        VStack(spacing: 12) {
            MultilineTextInput(
                text: $text,
                isResponding: isResponding,
                isAwaitingResponse: isAwaitingResponse,
                onSend: sendTapped
            )
                .focused(focus)
            #if os(iOS)
                .prefersDefaultFocus(false)
            #endif

            HStack(spacing: 12) {
                Spacer()
                Button(action: isResponding ? onCancel : sendTapped) {
                    ZStack {
                        Circle()
                            .fill(colorScheme == .dark ? .white : .black)
                            .frame(width: 34, height: 34)

                        Image(systemName: isResponding ? "square.fill" : "arrow.up")
                            .font(.system(size: isResponding ? 14 : 16, weight: .bold))
                            .opacity(isResponding ? 0.7 : 1)
                    }
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                }
                .buttonStyle(.plain)
                .disabled(isResponding ? !canCancel : !canSend)
            }
        }
        #if os(iOS)
        .padding(.top, 6)
        .padding(.bottom, 12)
        #else
        .padding(.vertical, 12)
        #endif
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .shadow(radius: 24)
        )
//        .modifier(GlassEffectModifier())
    }
}


struct GlassEffectModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
        } else {
            content
        }
    }
}
