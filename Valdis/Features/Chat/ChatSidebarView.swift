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
        .background(backgroundColor.opacity(0.5))
    }

    private var backgroundColor: Color {
        #if os(macOS)
            return Color(nsColor: .windowBackgroundColor)
        #else
            return Color(uiColor: .secondarySystemBackground)
        #endif
    }
}
