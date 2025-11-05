import Foundation

actor InferenceContextStore {
    struct Context {
        var inferenceId: UUID?
        var connectionId: UUID?
        var task: Task<Void, Never>?
    }

    private var contexts: [UUID: Context] = [:]
    private var conversationsByConnection: [UUID: Set<UUID>] = [:]

    func activeInferenceId(for conversationId: UUID) -> UUID? {
        contexts[conversationId]?.inferenceId
    }

    func activeConnectionId(for conversationId: UUID) -> UUID? {
        contexts[conversationId]?.connectionId
    }

    func setConnection(conversationId: UUID, connectionId: UUID?) {
        var context = contexts[conversationId] ?? Context()
        updateConnectionIndex(
            removing: context.connectionId,
            adding: connectionId,
            conversationId: conversationId
        )
        context.connectionId = connectionId
        storeOrRemoveContext(context, for: conversationId)
    }

    func setActive(
        conversationId: UUID,
        inferenceId: UUID,
        connectionId: UUID?
    ) {
        var context = contexts[conversationId] ?? Context()
        updateConnectionIndex(
            removing: context.connectionId,
            adding: connectionId,
            conversationId: conversationId
        )
        context.connectionId = connectionId
        context.inferenceId = inferenceId
        context.task = nil
        contexts[conversationId] = context
    }

    func attachTask(conversationId: UUID, inferenceId: UUID, task: Task<Void, Never>) {
        guard var context = contexts[conversationId], context.inferenceId == inferenceId else {
            task.cancel()
            return
        }
        context.task = task
        contexts[conversationId] = context
    }

    func cancel(conversationId: UUID) {
        guard let context = contexts.removeValue(forKey: conversationId) else { return }
        removeConversation(conversationId, from: context.connectionId)
        context.task?.cancel()
    }

    @discardableResult
    func cancel(conversationId: UUID, matching connectionId: UUID) -> Bool {
        guard let context = contexts[conversationId], context.connectionId == connectionId else {
            return false
        }
        contexts.removeValue(forKey: conversationId)
        removeConversation(conversationId, from: connectionId)
        context.task?.cancel()
        return true
    }

    func cancelAll(connectionId: UUID) {
        guard let conversations = conversationsByConnection.removeValue(forKey: connectionId) else {
            return
        }
        for conversationId in conversations {
            guard let context = contexts.removeValue(forKey: conversationId) else { continue }
            context.task?.cancel()
        }
    }

    func hasActiveInference(for conversationId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId != nil
    }

    func matches(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId == inferenceId
    }

    func conversations(for connectionId: UUID) -> [UUID] {
        Array(conversationsByConnection[connectionId] ?? [])
    }

    @discardableResult
    func clear(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId], context.inferenceId == inferenceId else { return false }
        contexts.removeValue(forKey: conversationId)
        removeConversation(conversationId, from: context.connectionId)
        return true
    }
}

private extension InferenceContextStore {
    func updateConnectionIndex(
        removing oldConnectionId: UUID?,
        adding newConnectionId: UUID?,
        conversationId: UUID
    ) {
        removeConversation(conversationId, from: oldConnectionId)
        guard let newConnectionId else { return }
        var conversations = conversationsByConnection[newConnectionId] ?? Set<UUID>()
        conversations.insert(conversationId)
        conversationsByConnection[newConnectionId] = conversations
    }

    func removeConversation(_ conversationId: UUID, from connectionId: UUID?) {
        guard let connectionId else { return }
        guard var conversations = conversationsByConnection[connectionId] else { return }
        conversations.remove(conversationId)
        if conversations.isEmpty {
            conversationsByConnection.removeValue(forKey: connectionId)
        } else {
            conversationsByConnection[connectionId] = conversations
        }
    }

    func storeOrRemoveContext(_ context: Context, for conversationId: UUID) {
        if context.inferenceId == nil, context.connectionId == nil, context.task == nil {
            contexts.removeValue(forKey: conversationId)
        } else {
            contexts[conversationId] = context
        }
    }
}
