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
    var showsReconnectBadge: Bool = false

    var body: some View {
        Button(action: action) {
            if showsReconnectBadge {
                ProgressView()
                    .progressViewStyle(.circular)
                    #if os(macOS)
                        .controlSize(.small)
                    #endif
                    .accessibilityHidden(false)
            } else {
                Label {
                    Text("Health check")
                } icon: {
                    Image(systemName: "stethoscope")
                }
            }
        }
        .accessibilityLabel("Run health check")
        .help("Run health check")
    }
}

struct ChatAudioInteractionToggleButton: View {
    @Binding var surface: ChatSurface

    var body: some View {
        Button(action: toggleInteraction) {
            Label(buttonTitle, systemImage: iconName)
        }
        .accessibilityLabel(accessibilityLabel)
        .help(accessibilityLabel)
    }

    private func toggleInteraction() {
        surface = surface == .messages ? .avatar : .messages
    }

    private var iconName: String {
        surface == .messages
            ? "waveform.and.person.filled"
            : "bubble.left.and.text.bubble.right.fill"
    }

    private var buttonTitle: String {
        surface == .messages ? "Avatar" : "Messages"
    }

    private var accessibilityLabel: String {
        surface == .messages ? "Switch to avatar view" : "Switch to messages view"
    }
}

struct SettingsButton: View {
    let action: () -> Void
    var showsIssueBadge: Bool = false

    var body: some View {
        Button(action: action) {
            SettingsButtonLabel(showsIssueBadge: showsIssueBadge)
        }
        .accessibilityLabel("Settings")
        .help("Settings")
    }
}

struct SettingsButtonLabel: View {
    var showsIssueBadge: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Label("Settings", systemImage: "gear")
            if showsIssueBadge {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .offset(x: 6, y: -6)
                    .accessibilityHidden(true)
            }
        }
    }
}
