//
//  WorkflowRuntimeClient.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-09.
//

import ComposableArchitecture

struct WorkflowRuntimeClient: Sendable {
    var run: @Sendable (AppIntent) -> AsyncStream<RuntimeEvent>
}

extension WorkflowRuntimeClient: DependencyKey {
    static let liveValue = WorkflowRuntimeClient { _ in AsyncStream { $0.finish() } }
    static let testValue = WorkflowRuntimeClient { _ in AsyncStream { $0.finish() } }
}

extension DependencyValues {
    var workflowRuntime: WorkflowRuntimeClient {
        get { self[WorkflowRuntimeClient.self] }
        set { self[WorkflowRuntimeClient.self] = newValue }
    }
}

extension WorkflowRuntimeClient {
    static func live(runtime: WorkflowRuntime) -> Self {
        WorkflowRuntimeClient { intent in
            runtime.run(intent)
        }
    }
}
