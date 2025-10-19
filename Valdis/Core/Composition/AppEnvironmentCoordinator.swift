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
    let realtimeAgentConnector: RealtimeAgentConnectionCoordinator?
    let realtimeAgentEventBridge: RealtimeAgentEventBridgeCoordinator?
    let selectionBootstrapper: SelectionBootstrapper

    init(
        realtimeServerManager: RealtimeServerManager,
        connectionContext: RealtimeServerConnectionContext,
        realtimeAgent: RealtimeAgent?
    ) {
        self.realtimeServer = RealtimeServerConnectorCoordinator(
            server: realtimeServerManager,
            context: connectionContext
        )
        if let realtimeAgent {
            self.realtimeAgentConnector = RealtimeAgentConnectionCoordinator(agent: realtimeAgent)
            self.realtimeAgentEventBridge = RealtimeAgentEventBridgeCoordinator(agent: realtimeAgent)
        } else {
            self.realtimeAgentConnector = nil
            self.realtimeAgentEventBridge = nil
        }
        self.selectionBootstrapper = SelectionBootstrapper()
    }
}
