import SwiftUI

struct MultilineTextInput: View {
    @Binding var text: String
    @State var placeholderText = "Ask a question…"
    var isResponding: Bool
    var isAwaitingResponse: Bool
    var onSend: () -> Void
    private let maxEditorHeight: CGFloat = 204

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholderText)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 10)
                    .allowsHitTesting(false)
            }

            baseEditor(textBinding: $text, disabled: isAwaitingResponse)
        }
    }

    @ViewBuilder
    private func baseEditor(textBinding: Binding<String>, disabled: Bool) -> some View {
        TextEditor(text: textBinding)
            .padding(0)
            .font(.system(size: 15))
            .lineSpacing(4)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 32, maxHeight: maxEditorHeight)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(disabled)
            #if os(macOS)
            .onKeyPress(.return, phases: .up) { press in
                if isResponding || press.modifiers.contains(.shift) {
                    return .ignored
                }
                trySend()
                return .handled
            }
            #endif
            .onSubmit { trySend() }
    }

    func trySend() {
        if !isResponding && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DispatchQueue.main.async {
                onSend()
            }
        }
    }
}
