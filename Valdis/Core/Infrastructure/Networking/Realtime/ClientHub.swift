import Foundation

actor ClientHub {
    struct Connection {
        let clientId: UUID
        var subscribedConversationId: UUID?
        var clientTools: [ToolDefinitionDTO]
        var useServerTools: Bool
    }

    private var connections: [UUID: Connection] = [:]
    private var subscribers: [UUID: Set<UUID>] = [:]

    func register() -> UUID {
        let clientId = UUID()
        connections[clientId] = Connection(
            clientId: clientId,
            subscribedConversationId: nil,
            clientTools: [],
            useServerTools: false
        )
        return clientId
    }

    @discardableResult
    func unregister(clientId: UUID) -> UUID? {
        guard let connection = connections.removeValue(forKey: clientId) else { return nil }
        var detachedConversation: UUID?
        if let conversationId = connection.subscribedConversationId {
            subscribers[conversationId]?.remove(clientId)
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

    func updateSubscription(clientId: UUID, conversationId: UUID?) -> SubscriptionChange {
        var change = SubscriptionChange(previousConversationId: nil, newConversationId: conversationId, becameFirstSubscriber: false)
        guard var connection = connections[clientId] else { return change }

        if let current = connection.subscribedConversationId {
            subscribers[current]?.remove(clientId)
            if subscribers[current]?.isEmpty == true {
                subscribers.removeValue(forKey: current)
            }
            change = SubscriptionChange(previousConversationId: current, newConversationId: conversationId, becameFirstSubscriber: false)
        }

        connection.subscribedConversationId = conversationId
        connections[clientId] = connection

        if let conversationId {
            var set = subscribers[conversationId] ?? []
            let wasEmpty = set.isEmpty
            set.insert(clientId)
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

    func connectionCount() -> Int {
        connections.count
    }

    func clientIds() -> [UUID] {
        Array(connections.keys)
    }

    func updateClientTools(
        clientId: UUID,
        tools: [ToolDefinitionDTO],
        useServerTools: Bool
    ) {
        guard var connection = connections[clientId] else { return }
        connection.clientTools = tools
        connection.useServerTools = useServerTools
        connections[clientId] = connection
    }

    func clientToolsSnapshot(for clientId: UUID) -> (tools: [ToolDefinitionDTO], useServerTools: Bool)? {
        guard let connection = connections[clientId] else { return nil }
        return (connection.clientTools, connection.useServerTools)
    }
}
