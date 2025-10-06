import SwiftUI

struct ChatBackgroundStyle: View {
    var body: some View {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

struct ChatUserBubbleBackground: View {
    var body: some View {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemFill)
        #endif
    }
}

func ChatComposerBackgroundColor() -> Color {
    #if os(macOS)
    Color(nsColor: .textBackgroundColor)
    #else
    Color(uiColor: .secondarySystemBackground)
    #endif
}

func ChatComposerStrokeColor() -> Color {
    Color.secondary.opacity(0.25)
}
