//
//  WorkflowSecretsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct WorkflowSecretsClient: Sendable {
    var hasSecret: @Sendable (_ keychainRef: String) async -> Bool
}

extension WorkflowSecretsClient {
    static func live() -> Self {
        Self(
            hasSecret: { keychainRef in
                guard keychainRef.isEmpty == false else { return false }
                do {
                    let stored = try SecretRepo.shared.get(for: keychainRef)
                    return stored?.isEmpty == false
                } catch {
                    return false
                }
            }
        )
    }
}

extension WorkflowSecretsClient {
    static let unimplemented = Self(
        hasSecret: { _ in
            XCTFail("WorkflowSecretsClient.hasSecret is unimplemented")
            return false
        }
    )
}

private enum WorkflowSecretsClientKey: DependencyKey {
    static let liveValue = WorkflowSecretsClient.unimplemented
}

extension DependencyValues {
    var workflowSecrets: WorkflowSecretsClient {
        get { self[WorkflowSecretsClientKey.self] }
        set { self[WorkflowSecretsClientKey.self] = newValue }
    }
}
