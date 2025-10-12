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
    @EnvironmentObject private var connection: RealtimeServerConnectionContext
    let content: () -> Content

    private var taskKey: String {
        let urlKey = deps.settings.realtimeWebSocketURL?.absoluteString ?? "nil"
        let statusKey: String
        switch connection.status {
        case .idle: statusKey = "idle"
        case .connecting: statusKey = "connecting"
        case .disconnecting: statusKey = "disconnecting"
        case .connected: statusKey = "connected"
        case .error: statusKey = "error"
        }
        return "\(urlKey)|\(statusKey)"
    }

    var body: some View {
        content()
            .task(id: taskKey) {
                guard let url = deps.settings.realtimeWebSocketURL else {
                    realtimeAgent.disconnect()
                    return
                }

                if deps.settings.isUsingLocalRealtimeServer, connection.status != .connected {
                    realtimeAgent.disconnect()
                    return
                }

                realtimeAgent.connect(url: url)
            }
            .onDisappear {
                realtimeAgent.disconnect()
            }
    }
}
