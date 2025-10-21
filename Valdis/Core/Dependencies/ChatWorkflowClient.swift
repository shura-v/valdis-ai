//
//  ChatWorkflowClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct ChatWorkflowClient: Sendable {
    var submit: @Sendable (_ event: ProviderResponseCreateEvent) async -> Void
    var requiresConnection: @Sendable () async -> Bool
}

extension ChatWorkflowClient {
    static let unimplemented = Self(
        submit: { _ in
            XCTFail("ChatWorkflowClient.submit is unimplemented")
        },
        requiresConnection: {
            XCTFail("ChatWorkflowClient.requiresConnection is unimplemented")
            return false
        }
    )
}

extension ChatWorkflowClient {
    static func live(manager: InferenceWorkflowManaging) -> Self {
        Self(
            submit: { event in await manager.submit(event: event) },
            requiresConnection: { await manager.requiresConnection() }
        )
    }
}

private enum ChatWorkflowClientKey: DependencyKey {
    static let liveValue = ChatWorkflowClient.unimplemented
}

extension DependencyValues {
    var chatWorkflow: ChatWorkflowClient {
        get { self[ChatWorkflowClientKey.self] }
        set { self[ChatWorkflowClientKey.self] = newValue }
    }
}
