import Foundation

actor ClientHub {
    private struct ConnectionInfo {
        var conversationId: UUID?
    }

    private var connections: [UUID: ConnectionInfo] = [:]
    private var subscribers: [UUID: Set<UUID>] = [:] // conversation_id -> connection ids

    func register(connectionId: UUID) {
        connections[connectionId] = ConnectionInfo(conversationId: nil)
    }

    func unregister(connectionId: UUID) -> UUID? {
        guard let info = connections.removeValue(forKey: connectionId) else { return nil }
        if let conversationId = info.conversationId {
            var set = subscribers[conversationId] ?? []
            set.remove(connectionId)
            if set.isEmpty {
                subscribers.removeValue(forKey: conversationId)
            } else {
                subscribers[conversationId] = set
            }
        }
        return info.conversationId
    }

    struct SubscriptionChange {
        let previousConversationId: UUID?
        let newConversationId: UUID?
        let previousCount: Int
        let newCount: Int
    }

    func updateSubscription(connectionId: UUID, conversationId: UUID?) -> SubscriptionChange {
        let previous = connections[connectionId]?.conversationId
        let previousCount = previous.flatMap { subscribers[$0]?.count } ?? 0

        if let previous {
            var set = subscribers[previous] ?? []
            set.remove(connectionId)
            if set.isEmpty {
                subscribers.removeValue(forKey: previous)
            } else {
                subscribers[previous] = set
            }
        }

        connections[connectionId] = ConnectionInfo(conversationId: conversationId)

        var newCount = 0
        if let conversationId {
            var set = subscribers[conversationId] ?? []
            set.insert(connectionId)
            subscribers[conversationId] = set
            newCount = set.count
        }

        return SubscriptionChange(
            previousConversationId: previous,
            newConversationId: conversationId,
            previousCount: previousCount,
            newCount: newCount
        )
    }

    func subscriberCount(for conversationId: UUID) -> Int {
        subscribers[conversationId]?.count ?? 0
    }

    func connections(for conversationId: UUID) -> [UUID] {
        Array(subscribers[conversationId] ?? [])
    }
}
