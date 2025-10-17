//
//  SecretRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Foundation

enum KeychainError: Error { case unexpectedStatus(OSStatus) }

final class SecretRepo: @unchecked Sendable {
    /// Сервис (scoping) для записей Keychain — используем bundle id приложения.
    static let shared = SecretRepo()

    func namespacedAccount(for key: String) -> String {
        return "\(AppEnvironment.shared.appName)::\(key)"
    }

    @discardableResult
    func set(_ secret: String, for ref: String, synchronizable: Bool? = nil) throws -> Bool {
        // UPSERT: сначала пробуем обновить запись с нужной синхронизацией,
        let account = namespacedAccount(for: ref)

        // MARK: - update
        let updateQuery = NSMutableDictionary()
        updateQuery[kSecClass] = kSecClassGenericPassword
        updateQuery[kSecAttrService] = AppEnvironment.shared.appName
        updateQuery[kSecAttrAccount] = account
        
        if let sync = synchronizable {
            updateQuery[kSecAttrSynchronizable] = sync ? kCFBooleanTrue : kCFBooleanFalse
        }

        let attrsToUpdate = NSMutableDictionary()
        attrsToUpdate[kSecValueData] = Data(secret.utf8)

        var status = SecItemUpdate(updateQuery, attrsToUpdate)
        if status == errSecSuccess { return true }
        if status != errSecItemNotFound { throw KeychainError.unexpectedStatus(status) }

        // MARK: - delete
        _ = try? delete(for: ref)

        // MARK: - add
        let addQuery = NSMutableDictionary()
        addQuery[kSecClass] = kSecClassGenericPassword
        addQuery[kSecAttrService] = AppEnvironment.shared.appName
        addQuery[kSecAttrAccount] = account
        addQuery[kSecValueData] = Data(secret.utf8)
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        if let sync = synchronizable {
            addQuery[kSecAttrSynchronizable] = sync ? kCFBooleanTrue : kCFBooleanFalse
        }

        status = SecItemAdd(addQuery, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }

    func get(for ref: String) throws -> String? {
        let query = NSMutableDictionary()
        query[kSecClass] = kSecClassGenericPassword
        query[kSecAttrService] = AppEnvironment.shared.appName
        query[kSecAttrAccount] = namespacedAccount(for: ref)
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecReturnData] = kCFBooleanTrue
        query[kSecAttrSynchronizable] = kSecAttrSynchronizableAny

        var result: AnyObject?
        let status = SecItemCopyMatching(query, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data else { return nil }

        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func delete(for ref: String) throws -> Bool {
        let query = NSMutableDictionary()
        query[kSecClass] = kSecClassGenericPassword
        query[kSecAttrService] = AppEnvironment.shared.appName
        query[kSecAttrAccount] = namespacedAccount(for: ref)
        query[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
        
        let status = SecItemDelete(query)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }
    
    @discardableResult
    func deleteAll() throws -> Bool {
        let query = NSMutableDictionary()
        query[kSecClass] = kSecClassGenericPassword
        query[kSecAttrService] = AppEnvironment.shared.appName
        query[kSecAttrSynchronizable] = kSecAttrSynchronizableAny

        let status = SecItemDelete(query)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }
}
