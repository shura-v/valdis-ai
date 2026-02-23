import SwiftUI
import UniformTypeIdentifiers

struct MultilineTextInput: View {
    @Binding var text: String
    var focusBinding: FocusState<Bool>.Binding?
    @State var placeholderText = "Ask a question…"
    @State private var editorHeight: CGFloat = 36
    var onSend: () -> Void
    var onEscape: () -> Bool
    var onPasteAttachments: ([NSItemProvider]) -> Void = { _ in }
    private let maxEditorHeight: CGFloat = 200
    private let maxEditorLengthCharacters: Int = AppEnvironment.shared.composerMaxCharacters

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholderText)
                    .font(.system(size: AppFonts.conversation))
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            baseEditor(textBinding: $text, clampLength: true, focusBinding: focusBinding)
        }
    }

    @ViewBuilder
    private func baseEditor(
        textBinding: Binding<String>,
        clampLength: Bool,
        focusBinding: FocusState<Bool>.Binding?
    ) -> some View {
        #if os(macOS)
            let editor = MacComposerTextView(
                text: textBinding,
                contentHeight: $editorHeight,
                minHeight: 36,
                maxHeight: maxEditorHeight,
                focusBinding: focusBinding,
                onSend: trySend,
                onEscape: onEscape,
                onPasteAttachments: onPasteAttachments
            )
            .frame(height: min(max(editorHeight, 36), maxEditorHeight))
        #else
            let editor = TextEditor(text: textBinding)
                .font(.system(size: AppFonts.conversation))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 36, maxHeight: maxEditorHeight)
                .onSubmit { trySend() }
        #endif

        if clampLength {
            #if os(macOS)
                editor
                    .onChange(of: textBinding.wrappedValue) { _, newValue in
                        let clamped = clampToEditorLimit(newValue)
                        if clamped != newValue {
                            textBinding.wrappedValue = clamped
                        }
                    }
            #else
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
            #endif
        } else {
            #if os(macOS)
                editor
            #else
                if let focusBinding {
                    editor.focused(focusBinding)
                } else {
                    editor
                }
            #endif
        }
    }

    private func clampToEditorLimit(_ value: String) -> String {
        guard value.count > maxEditorLengthCharacters else { return value }
        return String(value.prefix(maxEditorLengthCharacters))
    }

    private func trySend() {
        onSend()
    }
}
