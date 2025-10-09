import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

struct ChatSidebarView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatListView()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backgroundColor)
    }

    private var backgroundColor: Color {
        #if os(macOS)
            return Color(nsColor: .windowBackgroundColor)
        #else
            return Color(uiColor: .secondarySystemBackground)
        #endif
    }
}
