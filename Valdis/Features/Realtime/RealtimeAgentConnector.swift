//
//  RealtimeAgentConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import SwiftUI

struct RealtimeAgentConnector<Content: View>: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var connection: RealtimeServerConnectionContext
    @ObservedObject private var coordinator: RealtimeAgentConnectionCoordinator
    let content: () -> Content

    init(
        coordinator: RealtimeAgentConnectionCoordinator,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self._coordinator = ObservedObject(wrappedValue: coordinator)
        self.content = content
    }

    var body: some View {
        content()
            .task(id: coordinator.taskKey(settings: settings, status: connection.status)) {
                await coordinator.ensureConnection(settings: settings, status: connection.status)
            }
            .onAppear {
                coordinator.onAppear()
            }
            .onDisappear {
                coordinator.onDisappear()
            }
    }
}

@MainActor
final class RealtimeAgentConnectionCoordinator: ObservableObject {
    private let agent: any RealtimeAgentProtocol
    private var subscriberCount = 0
    private var lastURL: URL?

    @Published private var stateVersion: Int = 0

    init(agent: any RealtimeAgentProtocol) {
        self.agent = agent
    }

    func onAppear() {
        subscriberCount += 1
    }

    func onDisappear() {
        subscriberCount = max(0, subscriberCount - 1)
        if subscriberCount == 0 {
            agent.disconnect()
            lastURL = nil
            stateVersion &+= 1
        }
    }

    func taskKey(settings: AppSettings, status: RealtimeServerConnectionContext.Status) -> String {
        let urlKey = settings.realtimeWebSocketURL?.absoluteString ?? "nil"
        let statusKey: String
        switch status {
        case .idle: statusKey = "idle"
        case .connecting: statusKey = "connecting"
        case .disconnecting: statusKey = "disconnecting"
        case .connected: statusKey = "connected"
        case .error: statusKey = "error"
        }
        return "\(urlKey)|\(statusKey)|\(stateVersion)"
    }

    func ensureConnection(settings: AppSettings, status: RealtimeServerConnectionContext.Status) async {
        guard subscriberCount > 0 else { return }

        guard let url = settings.realtimeWebSocketURL else {
            if lastURL != nil {
                agent.disconnect()
                lastURL = nil
                stateVersion &+= 1
            }
            return
        }

        if settings.canUseLocalRealtimeServer, status != .connected {
            if lastURL != nil {
                agent.disconnect()
                lastURL = nil
                stateVersion &+= 1
            }
            return
        }

        if lastURL == url {
            return
        }

        agent.connect(url: url)
        lastURL = url
        stateVersion &+= 1
    }
}
