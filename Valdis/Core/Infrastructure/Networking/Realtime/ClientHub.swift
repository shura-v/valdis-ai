import Foundation

actor ClientHub {
    struct Connection {
        let connectionId: UUID
        let clientId: UUID
        var subscribedConversationId: UUID?
    }

    private var connections: [UUID: Connection] = [:]
    private var subscribers: [UUID: Set<UUID>] = [:]

    func register() -> (connectionId: UUID, clientId: UUID) {
        let connectionId = UUID()
        let clientId = UUID()
        connections[connectionId] = Connection(connectionId: connectionId, clientId: clientId, subscribedConversationId: nil)
        return (connectionId, clientId)
    }

    @discardableResult
    func unregister(connectionId: UUID) -> UUID? {
        guard let connection = connections.removeValue(forKey: connectionId) else { return nil }
        var detachedConversation: UUID?
        if let conversationId = connection.subscribedConversationId {
            subscribers[conversationId]?.remove(connectionId)
            if subscribers[conversationId]?.isEmpty == true {
                subscribers.removeValue(forKey: conversationId)
            }
            detachedConversation = conversationId
        }
        return detachedConversation
    }

    struct SubscriptionChange {
        let previousConversationId: UUID?
        let newConversationId: UUID?
        let becameFirstSubscriber: Bool
    }

    func updateSubscription(connectionId: UUID, conversationId: UUID?) -> SubscriptionChange {
        var change = SubscriptionChange(previousConversationId: nil, newConversationId: conversationId, becameFirstSubscriber: false)
        guard var connection = connections[connectionId] else { return change }

        if let current = connection.subscribedConversationId {
            subscribers[current]?.remove(connectionId)
            if subscribers[current]?.isEmpty == true {
                subscribers.removeValue(forKey: current)
            }
            change = SubscriptionChange(previousConversationId: current, newConversationId: conversationId, becameFirstSubscriber: false)
        }

        connection.subscribedConversationId = conversationId
        connections[connectionId] = connection

        if let conversationId {
            var set = subscribers[conversationId] ?? []
            let wasEmpty = set.isEmpty
            set.insert(connectionId)
            subscribers[conversationId] = set
            change = SubscriptionChange(previousConversationId: change.previousConversationId, newConversationId: conversationId, becameFirstSubscriber: wasEmpty)
        }

        return change
    }

    func subscribers(for conversationId: UUID) -> [UUID] {
        Array(subscribers[conversationId] ?? [])
    }

    func subscriberCount(for conversationId: UUID) -> Int {
        subscribers[conversationId]?.count ?? 0
    }

    func clientId(for connectionId: UUID) -> UUID? {
        connections[connectionId]?.clientId
    }

    func connectionCount() -> Int {
        connections.count
    }

    func connectionIds() -> [UUID] {
        Array(connections.keys)
    }
}
