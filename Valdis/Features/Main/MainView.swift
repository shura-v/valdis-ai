//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import SwiftUI

struct MainView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var lastConfiguredSizeClass: UserInterfaceSizeClass?

    private var isSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ChatSidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            ChatInterfaceView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Chat")
        }
        .onAppear(perform: configureInitialVisibility)
        .onChange(of: horizontalSizeClass) { newValue in
            configureInitialVisibility(for: newValue)
        }
        .toolbar { toolbarContent }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(macOS)
            ToolbarItem(placement: .navigation) {
                ToggleSidebarButton()
            }
        #else
            if #available(iOS 17.0, *) {
                ToolbarItem(placement: .topBarLeading) {
                    sidebarToggleButton
                }
            } else {
                ToolbarItem(placement: .navigationBarLeading) {
                    sidebarToggleButton
                }
            }
        #endif
    }

    @ViewBuilder
    private var sidebarToggleButton: some View {
        if #available(iOS 17.0, *) {
            ToggleSidebarButton {
                sidebarToggleLabel
            }
            .accessibilityLabel("Toggle sidebar")
        } else {
            Button(action: toggleSidebarVisibility) {
                sidebarToggleLabel
            }
            .accessibilityLabel("Toggle sidebar")
        }
    }

    private var sidebarToggleLabel: some View {
        Image(systemName: isSidebarVisible ? "sidebar.leading" : "sidebar.trailing")
    }

    private func toggleSidebarVisibility() {
        withAnimation {
            switch columnVisibility {
            case .all:
                columnVisibility = .detailOnly
            default:
                columnVisibility = .all
            }
        }
    }

    private func configureInitialVisibility() {
        configureInitialVisibility(for: horizontalSizeClass)
    }

    private func configureInitialVisibility(for sizeClass: UserInterfaceSizeClass?) {
        guard lastConfiguredSizeClass != sizeClass else { return }

        lastConfiguredSizeClass = sizeClass

        if sizeClass == .compact {
            columnVisibility = .detailOnly
        } else {
            columnVisibility = .all
        }
    }
}
