//
//  SetupHealthWorkflowRunnerClient.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct SetupHealthWorkflowRunnerClient: Sendable {
    var run: @Sendable (SetupHealthWorkflowRequest) async -> AsyncStream<SetupHealthWorkflowEvent>
}

extension SetupHealthWorkflowRunnerClient {
    static let unimplemented = Self(run: { _ in
        AsyncStream { continuation in
            XCTFail("SetupHealthWorkflowRunnerClient.run is unimplemented")
            continuation.finish()
        }
    })

    static func live(runner: SetupHealthWorkflowRunner) -> Self {
        Self(run: { request in
            await MainActor.run {
                runner.run(request: request)
            }
        })
    }
}

private enum SetupHealthWorkflowRunnerKey: DependencyKey {
    static let liveValue = SetupHealthWorkflowRunnerClient.unimplemented
}

extension DependencyValues {
    var setupHealthWorkflowRunner: SetupHealthWorkflowRunnerClient {
        get { self[SetupHealthWorkflowRunnerKey.self] }
        set { self[SetupHealthWorkflowRunnerKey.self] = newValue }
    }
}
