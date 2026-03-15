import SwiftUI

struct SettingsMultilineTextEditor: View {
    @Binding var text: String
    var minHeight: CGFloat = 40
    var maxHeight: CGFloat = 180
    var textSize: PlatformTextEditor.TextSize = .small
    var maxLength: Int? = nil

    var body: some View {
        PlatformTextEditor(
            text: $text,
            minHeight: minHeight,
            maxHeight: maxHeight,
            textSize: textSize,
            maxLength: maxLength
        )
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(editorBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(editorBorder, lineWidth: 1)
                }
        }
    }

    private var editorBackground: Color {
        #if os(macOS)
            Color(nsColor: .textBackgroundColor)
        #else
            Color(uiColor: .tertiarySystemBackground)
        #endif
    }

    private var editorBorder: Color {
        #if os(macOS)
            Color(nsColor: .separatorColor).opacity(0.35)
        #else
            Color(uiColor: .separator).opacity(0.35)
        #endif
    }
}
