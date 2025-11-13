import Foundation

actor InferenceContextStore {
    struct Context {
        var inferenceId: UUID
        var cancellation: InferenceCancellation?
    }

    private var contexts: [UUID: Context] = [:]

    func activeInferenceId(for conversationId: UUID) -> UUID? {
        contexts[conversationId]?.inferenceId
    }

    func setActive(
        conversationId: UUID,
        inferenceId: UUID,
        cancellation: InferenceCancellation?
    ) {
        contexts[conversationId] = Context(
            inferenceId: inferenceId,
            cancellation: cancellation
        )
    }

    func cancel(conversationId: UUID) {
        contexts.removeValue(forKey: conversationId)
    }

    func hasActiveInference(for conversationId: UUID) -> Bool {
        contexts[conversationId] != nil
    }

    func matches(conversationId: UUID, inferenceId: UUID) -> Bool {
        contexts[conversationId]?.inferenceId == inferenceId
    }

    @discardableResult
    func clear(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId], context.inferenceId == inferenceId else { return false }
        contexts.removeValue(forKey: conversationId)
        return true
    }

    func takeContext(conversationId: UUID) -> Context? {
        contexts.removeValue(forKey: conversationId)
    }
}
