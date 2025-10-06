//
//  RealtimeGateView.swift
//  Valdis
//
//  Created by super on 06.10.2025.
//


import SwiftUI


struct RealtimeGateView<Content: View>: View {
    @EnvironmentObject private var deps: AppDependencies
    private let server: RealtimeServerManager
     let content: () -> Content

    init(server: RealtimeServerManager, @ViewBuilder content: @escaping () -> Content) {
        self.server = server
        self.content = content
    }

    var body: some View {
        if deps.settings.isUsingLocalRealtimeServer {
            RealtimeServerView(server: server) {
                content()
            }
        } else {
            content()
        }
    }
}
