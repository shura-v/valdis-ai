//
//  ToolbarButtonComponents.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import SwiftUI

// MARK: - Individual Button Components

struct NewChatButton: View {
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Label("New chat", systemImage: "square.and.pencil")
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel("New chat")
        .help("New chat")
    }
}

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
        .help("Toggle sidebar")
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

struct CompactSidebarToggleButton: View {
    @Binding var isSidebarPresented: Bool
    
    var body: some View {
        Button(action: toggleSidebar) {
            Label("Toggle sidebar", systemImage: "sidebar.left")
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel("Toggle sidebar")
        .help("Toggle sidebar")
    }
    
    private func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.3)) {
            isSidebarPresented.toggle()
        }
    }
}

struct HealthCheckButton: View {
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.trianglehead.clockwise.heart.fill")
        }
        .accessibilityLabel("Run health check")
        .help("Run health check")
    }
}

struct SettingsButton: View {
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Image(systemName: "gear")
        }
        .accessibilityLabel("Settings")
        .help("Settings")
    }
}
