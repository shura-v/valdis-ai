import Foundation

struct DisconnectHookToken: Sendable, Equatable {
    let capability: Capability
    let connectionId: UUID
    let hookId: UUID
}

struct DisconnectHookBag: Sendable {
    private var storage: [Capability: [DisconnectHookToken]] = [:]

    mutating func insert(_ token: DisconnectHookToken) {
        storage[token.capability, default: []].append(token)
    }

    mutating func remove(_ token: DisconnectHookToken) {
        guard var tokens = storage[token.capability] else { return }
        tokens.removeAll { $0 == token }
        if tokens.isEmpty {
            storage.removeValue(forKey: token.capability)
        } else {
            storage[token.capability] = tokens
        }
    }

    mutating func takeAll(for capability: Capability) -> [DisconnectHookToken] {
        defer { storage[capability] = [] }
        return storage[capability] ?? []
    }

    mutating func removeAll() {
        storage.removeAll()
    }
}
