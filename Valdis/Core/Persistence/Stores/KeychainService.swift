//
//  KeychainService.swift
//  Valdis
//
//  Пер-секретное управление синхронизацией (iCloud Keychain).
//

import Foundation

protocol KeychainService {
    func namespacedKey(kind: SecretKind, for id: UUID?) -> String
    
    @discardableResult
    func setSecret(key: String, secret: Secret, synchronizable: Bool) throws -> Bool

    func getSecret(for key: String) throws -> Data?

    @discardableResult
    func deleteSecret(for key: String) throws -> Bool
}

enum KeychainError: Error { case unexpectedStatus(OSStatus) }

final class SystemKeychainService: KeychainService {
    /// Сервис (scoping) для записей Keychain — используем bundle id приложения.
    private let service = Bundle.main.bundleIdentifier ?? "Valdis"

    func namespacedKey(kind: SecretKind, for id: UUID?) -> String {
        if let id = id {
            return "\(service)::\(kind.rawValue)::\(id.uuidString)"
        }
        return "\(service)::\(kind.rawValue)"
    }

    @discardableResult
    func setSecret(key: String, secret: Secret, synchronizable: Bool) throws -> Bool {
        guard let value = secret.value, !value.isEmpty else {
            return try deleteSecret(for: key)
        }

        try deleteSecret(for: key)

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

    func getSecret(for key: String) throws -> Data? {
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
        return result as? Data
    }

    @discardableResult
    func deleteSecret(for key: String) throws -> Bool {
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
}
