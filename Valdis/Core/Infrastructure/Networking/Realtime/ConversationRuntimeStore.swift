import Foundation

actor ConversationRuntimeStore {
    struct Context {
        var inferenceId: UUID?
        var task: Task<Void, Never>?
    }

    private var contexts: [UUID: Context] = [:]

    func activeInferenceId(for conversationId: UUID) -> UUID? {
        contexts[conversationId]?.inferenceId
    }

    func setActive(
        conversationId: UUID,
        inferenceId: UUID
    ) {
        var context = contexts[conversationId] ?? Context()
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
        context.task?.cancel()
    }

    func hasActiveInference(for conversationId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId != nil
    }

    func matches(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId == inferenceId
    }

    @discardableResult
    func clear(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId], context.inferenceId == inferenceId else { return false }
        contexts.removeValue(forKey: conversationId)
        context.task?.cancel()
        return true
    }
}
