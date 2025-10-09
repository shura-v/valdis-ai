import SwiftUI

struct SidebarVisibilityToggleButton: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    private var isSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    var body: some View {
        Button(action: toggleSidebarVisibility) {
            Label("Toggle sidebar", systemImage: toggleIconName)
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel("Toggle sidebar")
    }

    private func toggleSidebarVisibility() {
        withAnimation(.easeInOut) {
            columnVisibility = isSidebarVisible ? .detailOnly : .all
        }
    }

    private var toggleIconName: String {
        isSidebarVisible ? "sidebar.leading" : "sidebar.trailing"
    }
}
