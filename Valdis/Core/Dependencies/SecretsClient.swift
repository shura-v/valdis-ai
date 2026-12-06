//
//  SecretsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import IssueReporting

struct SecretsClient: Sendable {
    var getSecret: @Sendable (_ keychainRef: String) async throws -> String?
    var hasSecret: @Sendable (_ keychainRef: String) async -> Bool
    var setSecret: @Sendable (_ secret: String, _ keychainRef: String) async throws -> Void
    var deleteSecret: @Sendable (_ keychainRef: String) async throws -> Void

    init(
        getSecret: @escaping @Sendable (_ keychainRef: String) async throws -> String? = { _ in nil },
        hasSecret: @escaping @Sendable (_ keychainRef: String) async -> Bool,
        setSecret: @escaping @Sendable (_ secret: String, _ keychainRef: String) async throws -> Void = { _, _ in },
        deleteSecret: @escaping @Sendable (_ keychainRef: String) async throws -> Void = { _ in }
    ) {
        self.getSecret = getSecret
        self.hasSecret = hasSecret
        self.setSecret = setSecret
        self.deleteSecret = deleteSecret
    }
}

extension SecretsClient {
    static func live() -> Self {
        Self(
            getSecret: { keychainRef in
                guard keychainRef.isEmpty == false else { return nil }
                return try SecretRepo.shared.get(for: keychainRef)
            },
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
        getSecret: { _ in
            reportIssue("SecretsClient.getSecret is unimplemented")
            return nil
        },
        hasSecret: { _ in
            reportIssue("SecretsClient.hasSecret is unimplemented")
            return false
        },
        setSecret: { _, _ in
            reportIssue("SecretsClient.setSecret is unimplemented")
        },
        deleteSecret: { _ in
            reportIssue("SecretsClient.deleteSecret is unimplemented")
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
