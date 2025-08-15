//
//  SecretAwareRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Foundation

enum KeychainError: Error { case unexpectedStatus(OSStatus) }

final class SecretRepositoryImpl: SecretRepository {
    /// Сервис (scoping) для записей Keychain — используем bundle id приложения.
    private let service = Bundle.main.bundleIdentifier ?? "Valdis"

    func namespacedKey(kind: SecretKind, for id: UUID?) -> String {
        if let id = id {
            return "\(service)::\(kind.rawValue)::\(id.uuidString)"
        }
        return "\(service)::\(kind.rawValue)"
    }

    @discardableResult
    func setSecret(_ secret: Secret, for id: UUID?, synchronizable: Bool) throws -> Bool {
        let kind = secret.kind
        let key = namespacedKey(kind: kind, for: id)
 
        guard let value = secret.value, !value.isEmpty else {
            return try deleteSecret(kind: kind, for: id)
        }

        try deleteSecret(kind: kind, for: id)

        var add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        if synchronizable {
            add[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }

        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }

    func getSecret(kind: SecretKind, for id: UUID?) throws -> Secret? {
        let key = namespacedKey(kind: kind, for: id)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
            // Ищем и локальные, и iCloud-записи.
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return Secret(kind: kind, value: result as? Data)
    }

    @discardableResult
    func deleteSecret(kind: SecretKind, for id: UUID?) throws -> Bool {
        let key = namespacedKey(kind: kind, for: id)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            // Удаляем обе версии (локальную и синхронизируемую).
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }
    
    @discardableResult
    func deleteAllSecrets() throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }
}
