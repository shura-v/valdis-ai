import SwiftUI
import UniformTypeIdentifiers

struct PlatformTextEditor: View {
    @Binding var text: String
    var focusBinding: FocusState<Bool>.Binding?
    var minHeight: CGFloat = 36
    var maxHeight: CGFloat = 128
    var maxLength: Int? = nil
    var onSend: (() -> Void)? = nil
    var onEscape: (() -> Bool)? = nil
    var onPasteAttachments: (([NSItemProvider]) -> Void)? = nil

    @State private var editorHeight: CGFloat = 36

    var body: some View {
        editor
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: text) { _, newValue in
                guard let maxLength else { return }
                let clamped = clamp(newValue, limit: maxLength)
                if clamped != newValue {
                    text = clamped
                }
            }
    }

    @ViewBuilder
    private var editor: some View {
        #if os(macOS)
            MacComposerTextView(
                text: $text,
                contentHeight: $editorHeight,
                minHeight: minHeight,
                maxHeight: maxHeight,
                focusBinding: focusBinding,
                onSend: onSend,
                onEscape: onEscape,
                onPasteAttachments: onPasteAttachments
            )
            .frame(height: min(max(editorHeight, minHeight), maxHeight))
        #else
            IOSComposerTextView(
                text: $text,
                contentHeight: $editorHeight,
                minHeight: minHeight,
                maxHeight: maxHeight,
                focusBinding: focusBinding,
                onPasteAttachments: onPasteAttachments
            )
            .frame(height: min(max(editorHeight, minHeight), maxHeight))
        #endif
    }

    private func clamp(_ value: String, limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(limit))
    }
}
