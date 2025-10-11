import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

struct ChatSidebarView: View {
    /// Callback для закрытия sidebar на iOS (опциональный)
    let onSidebarClose: (() -> Void)?
    
    init(onSidebarClose: (() -> Void)? = nil) {
        self.onSidebarClose = onSidebarClose
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatListView(onSidebarClose: onSidebarClose)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(sidebarBackground)
    }

    private var sidebarBackground: some View {
        #if os(macOS)
            VisualEffectBackground(material: .sidebar, blendingMode: .withinWindow)
                .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.5))
        #else
            VisualEffectBackground(style: .systemMaterial)
                .overlay(Color(uiColor: .systemBackground).opacity(0.5))
        #endif
    }
}
