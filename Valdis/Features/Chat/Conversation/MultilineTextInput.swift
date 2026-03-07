import SwiftUI
import UniformTypeIdentifiers

struct MultilineTextInput: View {
    @Binding var text: String
    var focusBinding: FocusState<Bool>.Binding?
    @State var placeholderText = "Ask a question…"
    var maxLength: Int = AppEnvironment.shared.composerMaxCharacters
    var onSend: () -> Void
    var onEscape: (() -> Bool)? = nil
    var onPasteAttachments: (([NSItemProvider]) -> Void)? = nil
    private let maxEditorHeight: CGFloat = 200 - 72

    var body: some View {
        PlatformTextEditor(
            text: $text,
            focusBinding: focusBinding,
            minHeight: 36,
            maxHeight: maxEditorHeight,
            textSize: .normal,
            maxLength: maxLength,
            onSend: onSend,
            onEscape: onEscape,
            onPasteAttachments: onPasteAttachments
        )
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
}
