//
//  SecretsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct SecretsClient: Sendable {
    var hasSecret: @Sendable (_ keychainRef: String) async -> Bool
}

extension SecretsClient {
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

extension SecretsClient {
    static let unimplemented = Self(
        hasSecret: { _ in
            XCTFail("SecretsClient.hasSecret is unimplemented")
            return false
        }
    )
}

private enum SecretsClientKey: DependencyKey {
    static let liveValue = SecretsClient.unimplemented
}

extension DependencyValues {
    var secretsClient: SecretsClient {
        get { self[SecretsClientKey.self] }
        set { self[SecretsClientKey.self] = newValue }
    }
}
