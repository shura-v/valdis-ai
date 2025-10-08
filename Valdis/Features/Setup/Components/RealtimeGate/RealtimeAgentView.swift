//
//  RealtimeAgentView.swift
//  Valdis
//
//  Created by super on 06.10.2025.
//


import SwiftUI

struct RealtimeAgentView<Content: View>: View {
    @EnvironmentObject private var realtimeAgent: RealtimeAgent
    @EnvironmentObject private var deps: AppDependencies
    let content: () -> Content

    var body: some View {
        content()
            .task(id: deps.settings.realtimeWebSocketURL) {
                if let url = deps.settings.realtimeWebSocketURL {
                    realtimeAgent.connect(url: url)
                }
            }
            .onDisappear {
                realtimeAgent.disconnect()
            }
    }
}
