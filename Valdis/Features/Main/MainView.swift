//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import SwiftUI

struct MainView: View {
    @State private var isSidebarVisible = true

    var body: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                ChatSidebarView()
                    .frame(width: 280)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            if isSidebarVisible {
                Divider()
            }

            ChatInterfaceView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Chat")
        .toolbar { toolbarContent }
        .animation(.easeInOut(duration: 0.2), value: isSidebarVisible)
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
                isSidebarVisible.toggle()
            }
        } label: {
            Image(systemName: isSidebarVisible ? "sidebar.leading" : "sidebar.trailing")
        }
        .accessibilityLabel("Toggle sidebar")
        .help("Toggle sidebar")
    }
}
