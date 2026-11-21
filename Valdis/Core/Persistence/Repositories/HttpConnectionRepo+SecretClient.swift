import Foundation
import Security

extension HttpConnectionRepo {
    /// Synchronous on the repo actor so edits cannot interleave between Keychain and SwiftData.
    struct SecretClient: Sendable {
        struct Item: Equatable, Sendable {
            var value: String
            var synchronizable: Bool = false
        }

        enum Edit: Sendable {
            case add(String, Item), remove(String, Item)

            var inverse: Self {
                switch self {
                case let .add(ref, item): .remove(ref, item)
                case let .remove(ref, item): .add(ref, item)
                }
            }
        }

        let read: @Sendable (_ ref: String) throws -> Item?
        /// Adds must not overwrite, deletes target one scope, and failures must not mutate the item.
        let write: @Sendable (Edit) throws -> Void

        init(read: @escaping @Sendable (String) throws -> Item?, write: @escaping @Sendable (Edit) throws -> Void) {
            self.read = { ref in try Self.credentialOperation { try read(ref) } }
            self.write = { edit in try Self.credentialOperation { try write(edit) } }
        }

        private static func credentialOperation<T>(_ operation: () throws -> T) throws -> T {
            do { return try operation() }
            catch let error as AppError { throw error }
            catch { throw AppError(code: .provider(.credentialUnavailable), underlying: AppError.from(error).underlying) }
        }

        static let live = Self(read: { ref in
            // A legacy account may exist in both scopes. One saved value cannot compensate deleting two.
            var found: Item?
            for sync in [false, true] {
                var query = query(for: ref, synchronizable: sync)
                query[kSecMatchLimit] = kSecMatchLimitOne
                query[kSecReturnData] = true
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                if status == errSecItemNotFound { continue }
                try check(status)
                guard found == nil else { throw failure(errSecDuplicateItem) }
                guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else { throw failure(errSecDecode) }
                found = Item(value: value, synchronizable: sync)
            }
            return found
        }, write: { edit in
            switch edit {
            case let .add(ref, item):
                var query = query(for: ref, synchronizable: item.synchronizable)
                query[kSecValueData] = Data(item.value.utf8)
                query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
                try check(SecItemAdd(query as CFDictionary, nil))
            case let .remove(ref, item):
                try check(SecItemDelete(query(for: ref, synchronizable: item.synchronizable) as CFDictionary))
            }
        })

        private static func query(for ref: String, synchronizable: Bool) -> [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: AppEnvironment.shared.appName,
             kSecAttrAccount: SecretRepo.shared.namespacedAccount(for: ref), kSecAttrSynchronizable: synchronizable]
        }

        private static func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else { throw failure(status) }
        }

        private static func failure(_ status: OSStatus) -> AppError {
            AppError(code: .provider(.credentialUnavailable), details: AppErrorDetails(["OSStatus": String(status)]))
        }
    }
}
