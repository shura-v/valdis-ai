import SwiftUI
import UniformTypeIdentifiers

struct MultilineTextInput: View {
    @Binding var text: String
    var focusBinding: FocusState<Bool>.Binding?
    @State var placeholderText = "Ask a question…"
    @State private var editorHeight: CGFloat = 36
    var onSend: () -> Void
    var onEscape: (() -> Bool)? = nil
    var onPasteAttachments: (([NSItemProvider]) -> Void)? = nil
    private let maxEditorHeight: CGFloat = 200 - 72
    private let maxEditorLengthCharacters: Int = AppEnvironment.shared.composerMaxCharacters

    var body: some View {
        baseEditor(textBinding: $text, focusBinding: focusBinding)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholderText)
                        .font(.system(size: AppFonts.conversation))
                        .lineSpacing(4)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
    }

    @ViewBuilder
    private func baseEditor(
        textBinding: Binding<String>,
        focusBinding: FocusState<Bool>.Binding?
    ) -> some View {
        #if os(macOS)
            let editor = MacComposerTextView(
                text: textBinding,
                contentHeight: $editorHeight,
                minHeight: 36,
                maxHeight: maxEditorHeight,
                focusBinding: focusBinding,
                onSend: onSend,
                onEscape: onEscape,
                onPasteAttachments: onPasteAttachments
            )
            .frame(height: min(max(editorHeight, 36), maxEditorHeight))
        #else
            let editor = IOSComposerTextView(
                text: textBinding,
                contentHeight: $editorHeight,
                minHeight: 36,
                maxHeight: maxEditorHeight,
                focusBinding: focusBinding,
                onPasteAttachments: onPasteAttachments
            )
            .frame(height: min(max(editorHeight, 36), maxEditorHeight))
        #endif

        editor
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: textBinding.wrappedValue) { _, newValue in
                let clamped = clampToEditorLimit(newValue)
                if clamped != newValue {
                    textBinding.wrappedValue = clamped
                }
            }
    }

    private func clampToEditorLimit(_ value: String) -> String {
        guard value.count > maxEditorLengthCharacters else { return value }
        return String(value.prefix(maxEditorLengthCharacters))
    }
}
