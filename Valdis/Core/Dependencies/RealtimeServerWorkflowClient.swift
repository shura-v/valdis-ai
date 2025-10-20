//
//  RealtimeServerWorkflowClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct RealtimeServerWorkflowClient: Sendable {
    var run: @Sendable (ServerAppIntent) async -> AsyncStream<RealtimeServerWorkflowEvent>
}

extension RealtimeServerWorkflowClient {
    static func live(runner: RealtimeServerWorkflowRunner) -> Self {
        Self(
            run: { intent in
                await runner.run(intent: intent)
            }
        )
    }
}

extension RealtimeServerWorkflowClient {
    static let unimplemented = Self(
        run: { _ in
            XCTFail("RealtimeServerWorkflowClient.run is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )
}

private enum RealtimeServerWorkflowClientKey: DependencyKey {
    static let liveValue = RealtimeServerWorkflowClient.unimplemented
}

extension DependencyValues {
    var realtimeServerWorkflow: RealtimeServerWorkflowClient {
        get { self[RealtimeServerWorkflowClientKey.self] }
        set { self[RealtimeServerWorkflowClientKey.self] = newValue }
    }
}
