//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import SwiftUI

struct MainView: View {
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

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
        .toolbar { toolbarContent }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(macOS)
            ToolbarItem(placement: .navigation) {
                sidebarToggleButton
            }
        #else
            ToolbarItem(placement: .navigationBarLeading) {
                sidebarToggleButton
            }
        #endif
    }

    private var sidebarToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                columnVisibility = isSidebarVisible ? .detailOnly : .all
            }
        } label: {
            Image(systemName: isSidebarVisible ? "sidebar.leading" : "sidebar.trailing")
        }
        .accessibilityLabel("Toggle sidebar")
        .help("Toggle sidebar")
    }
}
