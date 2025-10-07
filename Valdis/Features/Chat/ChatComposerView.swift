import SwiftUI

struct ChatComposerView: View {
    @Binding var text: String
    var isResponding: Bool
    var canSend: Bool
    var canCancel: Bool
    var onSend: () -> Void
    var onCancel: () -> Void
    var focus: FocusState<Bool>.Binding

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            MultilineTextInput(text: $text, isResponding: isResponding, onSend: onSend)
                .focused(focus)

            HStack(spacing: 12) {
                Spacer()
                Button(action: isResponding ? onCancel : onSend) {
                    ZStack {
                        Circle()
                            .fill(colorScheme == .dark ? .white : .black)
                            .frame(width: 32, height: 32)

                        Image(systemName: isResponding ? "square.fill" : "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                    }
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                }
                .buttonStyle(.plain)
                .disabled(isResponding ? !canCancel : !canSend)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.thinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }
}
