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
    var setSecret: @Sendable (_ secret: String, _ keychainRef: String) async throws -> Void
    var deleteSecret: @Sendable (_ keychainRef: String) async throws -> Void

    init(
        hasSecret: @escaping @Sendable (_ keychainRef: String) async -> Bool,
        setSecret: @escaping @Sendable (_ secret: String, _ keychainRef: String) async throws -> Void = { _, _ in },
        deleteSecret: @escaping @Sendable (_ keychainRef: String) async throws -> Void = { _ in }
    ) {
        self.hasSecret = hasSecret
        self.setSecret = setSecret
        self.deleteSecret = deleteSecret
    }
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
            },
            setSecret: { secret, keychainRef in
                guard keychainRef.isEmpty == false else { return }
                _ = try SecretRepo.shared.set(secret, for: keychainRef)
            },
            deleteSecret: { keychainRef in
                guard keychainRef.isEmpty == false else { return }
                _ = try SecretRepo.shared.delete(for: keychainRef)
            }
        )
    }
}

extension SecretsClient {
    static let unimplemented = Self(
        hasSecret: { _ in
            XCTFail("SecretsClient.hasSecret is unimplemented")
            return false
        },
        setSecret: { _, _ in
            XCTFail("SecretsClient.setSecret is unimplemented")
        },
        deleteSecret: { _ in
            XCTFail("SecretsClient.deleteSecret is unimplemented")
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
