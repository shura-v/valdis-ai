//
//  SecretAwareRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Foundation


@MainActor
protocol SecretAwareRepository {
    var keychain: KeychainService { get }
}

extension SecretAwareRepository {
    func setSecret(secret: Secret, for id: UUID?, synchronizable: Bool) throws {
        let key = keychain.namespacedKey(kind: secret.kind, for: id)
        try keychain.setSecret(key: key, secret: secret, synchronizable: synchronizable)
    }

    func getSecret(for id: UUID, kind: SecretKind) throws -> String? {
        let key = keychain.namespacedKey(kind: kind, for: id)
        guard let data = try keychain.getSecret(for: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deleteSecret(for id: UUID, kind: SecretKind) throws {
        let key = keychain.namespacedKey(kind: kind, for: id)
        _ = try keychain.deleteSecret(for: key)
    }
}
