//
//  RealtimeAgentConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import SwiftUI

struct RealtimeAgentConnector<Content: View>: View {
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
