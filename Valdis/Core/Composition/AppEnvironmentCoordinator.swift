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

    init(
        realtimeServerWorkflow: RealtimeServerWorkflowClient,
        connectionContext: RealtimeServerConnectionContext
    ) {
        self.realtimeServer = RealtimeServerConnectorCoordinator(
            workflow: realtimeServerWorkflow,
            context: connectionContext
        )
    }
}
