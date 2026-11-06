import Foundation
import Logging
import MCP

/// Keychain-backed OAuth token storage for one MCP source.
/// The SDK reads and writes tokens synchronously, so Keychain access stays synchronous too.
final class MCPAuthorizationTokenStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private let reference: String
    private let secretRepo: SecretRepo
    private let logger = Logger(label: "MCPAuthorizationTokenStorage")
    private var isValid = true

    init(reference: String, secretRepo: SecretRepo = .shared) {
        self.reference = reference
        self.secretRepo = secretRepo
    }

    func save(_ token: OAuthAccessToken) {
        lock.lock()
        defer { lock.unlock() }
        guard isValid else { return }

        do {
            let data = try JSONEncoder().encode(token)
            try secretRepo.set(String(decoding: data, as: UTF8.self), for: reference)
        } catch {
            logger.error(
                "Failed to store MCP credentials",
                metadata: ["reference": "\(reference)", "error": "\(error)"]
            )
        }
    }

    func load() -> OAuthAccessToken? {
        lock.lock()
        defer { lock.unlock() }
        guard isValid else { return nil }

        do {
            guard let secret = try secretRepo.get(for: reference) else { return nil }
            return try JSONDecoder().decode(OAuthAccessToken.self, from: Data(secret.utf8))
        } catch {
            logger.error(
                "Failed to load MCP credentials",
                metadata: ["reference": "\(reference)", "error": "\(error)"]
            )
            return nil
        }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        deleteStoredToken()
    }

    /// Deletes stored credentials and ignores any later SDK writes to this instance.
    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        isValid = false
        deleteStoredToken()
    }

    private func deleteStoredToken() {
        do {
            try secretRepo.delete(for: reference)
        } catch {
            logger.error(
                "Failed to delete MCP credentials",
                metadata: ["reference": "\(reference)", "error": "\(error)"]
            )
        }
    }
}
