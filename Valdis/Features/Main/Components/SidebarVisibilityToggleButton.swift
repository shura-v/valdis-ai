import SwiftUI

struct SidebarVisibilityToggleButton: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    private var isSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    var body: some View {
        #if os(macOS)
            ToggleSidebarButton()
        #else
            Button(action: toggleSidebarVisibility) {
                Image(systemName: isSidebarVisible ? "sidebar.leading" : "sidebar.trailing")
            }
            .accessibilityLabel("Toggle sidebar")
        #endif
    }

    private func toggleSidebarVisibility() {
        withAnimation(.easeInOut) {
            switch columnVisibility {
            case .all:
                columnVisibility = .detailOnly
            default:
                columnVisibility = .all
            }
        }
    }
}
