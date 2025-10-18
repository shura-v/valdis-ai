//
//  WorkflowRuntimeClient.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct WorkflowRuntimeClient: Sendable {
    var run: @Sendable (AppIntent) async -> AsyncStream<RuntimeEvent>
}

extension WorkflowRuntimeClient {
    static let unimplemented = Self(run: { _ in
        AsyncStream { continuation in
            XCTFail("WorkflowRuntimeClient.run is unimplemented")
            continuation.finish()
        }
    })

    static func live(runtime: WorkflowRuntime) -> Self {
        Self(run: { intent in await runtime.run(intent) })
    }
}

private enum WorkflowRuntimeKey: DependencyKey {
    static let liveValue = WorkflowRuntimeClient.unimplemented
}

extension DependencyValues {
    var workflowRuntime: WorkflowRuntimeClient {
        get { self[WorkflowRuntimeKey.self] }
        set { self[WorkflowRuntimeKey.self] = newValue }
    }
}
