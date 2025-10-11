import SwiftUI

struct MultilineTextInput: View {
    @Binding var text: String
    @State var placeholderText = "Ask a question…"
    var onSend: () -> Void
    private let maxEditorHeight: CGFloat = 204

    var body: some View {
        ZStack(alignment: .topLeading) {
            baseEditor(textBinding: $placeholderText)
                .foregroundStyle(.secondary)
                .opacity(text.isEmpty ? 1 : 0)
                .allowsHitTesting(false)

            baseEditor(textBinding: $text)
        }
    }

    @ViewBuilder
    private func baseEditor(textBinding: Binding<String>) -> some View {
        TextEditor(text: textBinding)
            .padding(0)
            .font(.system(size: 15))
            .lineSpacing(4)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.automatic)
            .frame(minHeight: 32, maxHeight: maxEditorHeight)
            .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    return .ignored
                }
                // Подавить появление переноса строки сразу при нажатии
                return .handled
            }
            .onKeyPress(.return, phases: .up) { press in
                if press.modifiers.contains(.shift) {
                    return .ignored
                }
                trySend()
                return .handled
            }
            #endif
            .onSubmit { trySend() }
    }

    func trySend() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            DispatchQueue.main.async {
                onSend()
            }
        }
    }
}
