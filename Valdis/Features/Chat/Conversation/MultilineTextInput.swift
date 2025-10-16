import SwiftUI

struct MultilineTextInput: View {
    @Binding var text: String
    @State var placeholderText = "Ask a question…"
    var onSend: () -> Void
    private let maxEditorHeight: CGFloat = 200

    var body: some View {
        ZStack(alignment: .topLeading) {
            baseEditor(textBinding: $placeholderText)
                .opacity(text.isEmpty ? 0.5 : 0)
                .allowsHitTesting(false)

            baseEditor(textBinding: $text)
        }
    }

    @ViewBuilder
    private func baseEditor(textBinding: Binding<String>) -> some View {
        TextEditor(text: textBinding)
            .font(.system(size: AppFonts.conversation))
            .lineSpacing(4)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 32, maxHeight: maxEditorHeight)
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

    private func trySend() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            DispatchQueue.main.async {
                onSend()
            }
        }
    }
}
