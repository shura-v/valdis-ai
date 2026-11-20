import Foundation

protocol StatefulSession: AnyObject, Sendable {}

actor ConversationRuntimeStore {
    struct Context {
        var inferenceId: UUID?
        var responseID: UUID?
        var skipTools = false
        var task: Task<Void, Never>?
        var conversationSession: StatefulSession?

        func hasActiveInference() -> Bool {
            inferenceId != nil
        }

        func isEmpty() -> Bool {
            inferenceId == nil
                && responseID == nil
                && task == nil
                && conversationSession == nil
        }
    }

    private var contexts: [UUID: Context] = [:]

    func activeInferenceId(for conversationId: UUID) -> UUID? {
        contexts[conversationId]?.inferenceId
    }

    func activeResponseID(for conversationId: UUID) -> UUID? {
        contexts[conversationId]?.responseID
    }

    func setActive(
        conversationId: UUID,
        inferenceId: UUID,
        responseID: UUID? = nil,
        task: Task<Void, Never>? = nil
    ) {
        var context = contexts[conversationId] ?? Context()
        // Ensure we don't leak a previously running Task when starting a new inference.
        context.task?.cancel()
        context.inferenceId = inferenceId
        context.responseID = responseID
        context.skipTools = false
        context.task = task
        contexts[conversationId] = context
    }

    // Stop either revokes the caller before registration or finds the task under its responseID.
    func startInference(
        conversationId: UUID,
        inferenceId: UUID,
        responseID: UUID,
        operation: @escaping @Sendable () async -> Void
    ) throws -> Task<Void, Never> {
        try Task.checkCancellation()
        let task = Task(operation: operation)
        setActive(conversationId: conversationId, inferenceId: inferenceId, responseID: responseID, task: task)
        return task
    }

    func cancelInference(conversationId: UUID, responseID: UUID? = nil) {
        guard var context = contexts[conversationId], responseID == nil || responseID == context.responseID else { return }
        context.task?.cancel()
        context.task = nil
        updateContext(conversationId: conversationId, context: context)
    }

    func hasActiveInference(for conversationId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.hasActiveInference()
    }

    func matches(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId == inferenceId
    }

    func requestToolSkip(
        conversationId: UUID,
        responseID: UUID? = nil
    ) -> Bool {
        guard var context = contexts[conversationId], context.inferenceId != nil else { return false }
        if let responseID, context.responseID != responseID {
            return false
        }
        context.skipTools = true
        contexts[conversationId] = context
        return true
    }

    func shouldSkipTools(
        conversationId: UUID,
        inferenceId: UUID
    ) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId == inferenceId && context.skipTools
    }

    /// Clears the active inference state only if it still matches `inferenceId`.
    ///
    /// Why: a previous inference Task may finish late after a newer inference has already become active.
    /// Example:
    /// - Start inference A (`setActive(..., inferenceId: A)`), start its Task.
    /// - User immediately starts inference B (`setActive(..., inferenceId: B)`), so the store now holds B.
    /// - Late finalize of A calls `clear(conversationId, inferenceId: A)`.
    ///   If we cleared unconditionally, we'd wipe B; with ID check we return `false` and keep the active B.
    @discardableResult
    func clear(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard var context = contexts[conversationId], context.inferenceId == inferenceId else { return false }
        context.task?.cancel()
        context.inferenceId = nil
        context.responseID = nil
        context.skipTools = false
        context.task = nil
        contexts[conversationId] = context.isEmpty() ? nil : context
        return true
    }

    func conversationSession(for conversationId: UUID) -> StatefulSession? {
        contexts[conversationId]?.conversationSession
    }

    func setConversationSession(
        _ session: StatefulSession,
        for conversationId: UUID
    ) {
        var context = contexts[conversationId] ?? Context()
        context.conversationSession = session
        contexts[conversationId] = context
    }

    func clearSessions(for conversationId: UUID) {
        guard var context = contexts[conversationId] else { return }
        context.conversationSession = nil
        updateContext(conversationId: conversationId, context: context)
    }

    // Retry replaces the session, not the registered producer that owns the turn.
    func resetForOverflowRetry(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard !Task.isCancelled, var context = contexts[conversationId], context.inferenceId == inferenceId else { return false }
        context.conversationSession = nil
        context.skipTools = false
        contexts[conversationId] = context
        return true
    }

    /// Returns the current conversation session without validating instructions.
    func existingConversationSession(for conversationId: UUID) -> StatefulSession? {
        contexts[conversationId]?.conversationSession
    }

    /// Clears all in-memory runtime state for the conversation: cancels any active inference and drops sessions.
    func clearRuntime(conversationId: UUID) {
        guard var context = contexts[conversationId] else { return }
        context.task?.cancel()
        context.task = nil
        context.inferenceId = nil
        context.responseID = nil
        context.skipTools = false
        context.conversationSession = nil
        updateContext(conversationId: conversationId, context: context)
    }

    private func updateContext(conversationId: UUID, context: Context) {
        if context.isEmpty() {
            contexts.removeValue(forKey: conversationId)
        } else {
            contexts[conversationId] = context
        }
    }
}
