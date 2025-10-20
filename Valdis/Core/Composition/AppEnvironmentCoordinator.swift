//
//  AppEnvironmentCoordinator.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-16.
//

import Combine
import Foundation

@MainActor
final class AppEnvironmentCoordinator: ObservableObject {
    let realtimeServer: RealtimeServerConnectorCoordinator
    let realtimeAgentConnector: RealtimeAgentConnectionCoordinator
    let realtimeAgentEventBridge: RealtimeAgentEventBridgeCoordinator

    init(
        realtimeServerManager: RealtimeServerManager,
        connectionContext: RealtimeServerConnectionContext,
        realtimeAgent: any RealtimeAgentProtocol
    ) {
        self.realtimeServer = RealtimeServerConnectorCoordinator(
            server: realtimeServerManager,
            context: connectionContext
        )
        self.realtimeAgentConnector = RealtimeAgentConnectionCoordinator(agent: realtimeAgent)
        self.realtimeAgentEventBridge = RealtimeAgentEventBridgeCoordinator(agent: realtimeAgent)
    }
}
