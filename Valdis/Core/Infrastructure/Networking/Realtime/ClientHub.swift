import Foundation

actor ClientHub {
    struct Connection {
        var subscribedConversationId: UUID?
        var toolsEnabled: Bool
        var clientTools: [ToolDefinitionDTO]
        var useServerTools: Bool
    }

    private var connections: [UUID: Connection] = [:]
    private var subscribers: [UUID: Set<UUID>] = [:]

    func register() -> UUID {
        let clientId = UUID()
        connections[clientId] = Connection(
            subscribedConversationId: nil,
            toolsEnabled: false,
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
        toolsEnabled: Bool,
        tools: [ToolDefinitionDTO],
        useServerTools: Bool
    ) {
        guard var connection = connections[clientId] else { return }
        connection.toolsEnabled = toolsEnabled
        connection.clientTools = tools
        connection.useServerTools = useServerTools
        connections[clientId] = connection
    }

    func clientToolsSnapshot(for clientId: UUID) -> (toolsEnabled: Bool, tools: [ToolDefinitionDTO], useServerTools: Bool)? {
        guard let connection = connections[clientId] else { return nil }
        return (connection.toolsEnabled, connection.clientTools, connection.useServerTools)
    }

    static func mergeToolCatalog(
        clientToolsEnabled: Bool,
        clientTools: [ToolDefinitionDTO],
        includeServerLocalTools: Bool,
        serverLocalTools: [ToolDefinitionDTO] = [],
        mcpTools: [ToolDefinitionDTO] = []
    ) -> [ToolDefinitionDTO] {
        guard clientToolsEnabled else { return [] }
        let clientKnownNames = Set(clientTools.map(\.name))
        var mergedTools = clientTools.filter(\.enabled)
        var appendedNames = Set(mergedTools.map(\.name))

        if includeServerLocalTools {
            appendTools(
                serverLocalTools,
                suppressing: clientKnownNames,
                into: &mergedTools,
                appendedNames: &appendedNames
            )
        }

        appendTools(
            mcpTools,
            suppressing: clientKnownNames.union(appendedNames),
            into: &mergedTools,
            appendedNames: &appendedNames
        )

        return mergedTools
    }

    private static func appendTools(
        _ candidates: [ToolDefinitionDTO],
        suppressing suppressedNames: Set<String>,
        into mergedTools: inout [ToolDefinitionDTO],
        appendedNames: inout Set<String>
    ) {
        for tool in candidates where tool.enabled {
            guard !suppressedNames.contains(tool.name), !appendedNames.contains(tool.name) else { continue }
            mergedTools.append(tool)
            appendedNames.insert(tool.name)
        }
    }
}
