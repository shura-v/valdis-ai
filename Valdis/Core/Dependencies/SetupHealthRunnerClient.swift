//
//  SetupHealthRunnerClient.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct SetupHealthRunnerClient: Sendable {
    var run: @Sendable (SetupHealthRequest) async -> AsyncStream<SetupHealthEvent>
}

extension SetupHealthRunnerClient {
    static let unimplemented = Self(run: { _ in
        AsyncStream { continuation in
            XCTFail("SetupHealthRunnerClient.run is unimplemented")
            continuation.finish()
        }
    })

    static func live(runner: SetupHealthRunner) -> Self {
        Self(run: { request in
            await MainActor.run {
                runner.run(request: request)
            }
        })
    }
}

private enum SetupHealthRunnerKey: DependencyKey {
    static let liveValue = SetupHealthRunnerClient.unimplemented
}

extension DependencyValues {
    var setupHealthRunner: SetupHealthRunnerClient {
        get { self[SetupHealthRunnerKey.self] }
        set { self[SetupHealthRunnerKey.self] = newValue }
    }
}
