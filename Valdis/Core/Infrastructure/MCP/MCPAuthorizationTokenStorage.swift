#if os(macOS)
import Foundation
import MCP

final class MCPAuthorizationTokenStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private let storage: InMemoryTokenStorage
    private var isValid = true

    init(storage: InMemoryTokenStorage = InMemoryTokenStorage()) {
        self.storage = storage
    }

    func save(_ token: OAuthAccessToken) {
        lock.lock()
        defer { lock.unlock() }
        guard isValid else { return }
        storage.save(token)
    }

    func load() -> OAuthAccessToken? {
        lock.lock()
        defer { lock.unlock() }
        guard isValid else { return nil }
        return storage.load()
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        storage.clear()
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        isValid = false
        storage.clear()
    }
}
#endif
