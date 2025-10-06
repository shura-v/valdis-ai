import SwiftUI

struct ChatComposerView: View {
    @Binding var text: String
    var isResponding: Bool
    var canSend: Bool
    var canCancel: Bool
    var onSend: () -> Void
    var onCancel: () -> Void
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            MultilineTextInput(text: $text, isResponding: isResponding, onSend: onSend)
                .frame(minHeight: 36, maxHeight: 140)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ChatComposerBackgroundColor())
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(ChatComposerStrokeColor())
                )
                .focused(focus)

            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: [.command])

            Button(action: onCancel) {
                Image(systemName: "square.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(isResponding ? .red : .secondary)
            .disabled(!canCancel)
        }
    }
}
