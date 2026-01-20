import SwiftUI

struct MultilineTextInput: View {
    @Binding var text: String
    var focusBinding: FocusState<Bool>.Binding?
    @State var placeholderText = "Ask a question…"
    var onSend: () -> Void
    var onEscape: () -> Bool
    private let maxEditorHeight: CGFloat = 200
    private let maxEditorLengthBytes: Int = 12 * 1024

    var body: some View {
        ZStack(alignment: .topLeading) {
            baseEditor(textBinding: $placeholderText, clampLength: false, focusBinding: nil)
                .opacity(text.isEmpty ? 0.5 : 0)
                .allowsHitTesting(false)

            baseEditor(textBinding: $text, clampLength: true, focusBinding: focusBinding)
        }
    }

    @ViewBuilder
    private func baseEditor(
        textBinding: Binding<String>,
        clampLength: Bool,
        focusBinding: FocusState<Bool>.Binding?
    ) -> some View {
        let editor = TextEditor(text: textBinding)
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
                .onKeyPress(.escape, phases: .down) { _ in
                    return onEscape() ? .handled : .ignored
                }
            #endif
            .onSubmit { trySend() }

        if clampLength {
            if let focusBinding {
                editor
                    .focused(focusBinding)
                    .onChange(of: textBinding.wrappedValue) { _, newValue in
                        let clamped = clampToEditorLimit(newValue)
                        if clamped != newValue {
                            textBinding.wrappedValue = clamped
                        }
                    }
            } else {
                editor
                    .onChange(of: textBinding.wrappedValue) { _, newValue in
                        let clamped = clampToEditorLimit(newValue)
                        if clamped != newValue {
                            textBinding.wrappedValue = clamped
                        }
                    }
            }
        } else {
            if let focusBinding {
                editor.focused(focusBinding)
            } else {
                editor
            }
        }
    }

    private func clampToEditorLimit(_ value: String) -> String {
        var byteCount = 0
        var endIndex = value.unicodeScalars.startIndex
        var index = endIndex

        while index < value.unicodeScalars.endIndex {
            let scalar = value.unicodeScalars[index]
            let scalarBytes = scalar.utf8.count
            if byteCount + scalarBytes > maxEditorLengthBytes {
                break
            }
            byteCount += scalarBytes
            endIndex = value.unicodeScalars.index(after: index)
            index = endIndex
        }

        if endIndex == value.unicodeScalars.endIndex {
            return value
        }

        return String(value.unicodeScalars[..<endIndex])
    }

    private func trySend() {
        onSend()
    }
}
