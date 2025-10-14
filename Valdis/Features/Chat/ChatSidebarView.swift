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
        ChatListView(onSidebarClose: onSidebarClose)
        #if os(iOS)
            .keyboardSuspendRestore()
        #endif
    }
}
