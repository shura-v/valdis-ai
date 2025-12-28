import Foundation
import FoundationModels

actor ConversationRuntimeStore {
    struct Context {
        var inferenceId: UUID?
        var task: Task<Void, Never>?
        var conversationSession: LanguageModelSession?
        var summarizerSession: LanguageModelSession?

        func hasActiveInference() -> Bool {
            inferenceId != nil
        }

        func isEmpty() -> Bool {
            inferenceId == nil
                && task == nil
                && conversationSession == nil
                && summarizerSession == nil
        }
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
        // Ensure we don't leak a previously running Task when starting a new inference.
        context.task?.cancel()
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
        guard var context = contexts[conversationId] else { return }
        context.task?.cancel()
        context.task = nil
        context.inferenceId = nil
        if context.isEmpty() {
            contexts.removeValue(forKey: conversationId)
        } else {
            contexts[conversationId] = context
        }
    }

    func hasActiveInference(for conversationId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.hasActiveInference()
    }

    func matches(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard let context = contexts[conversationId] else { return false }
        return context.inferenceId == inferenceId
    }

    @discardableResult
    func clear(conversationId: UUID, inferenceId: UUID) -> Bool {
        guard var context = contexts[conversationId], context.inferenceId == inferenceId else { return false }
        context.task?.cancel()
        context.inferenceId = nil
        context.task = nil
        if context.isEmpty() {
            contexts.removeValue(forKey: conversationId)
        } else {
            contexts[conversationId] = context
        }
        return true
    }

    func conversationSession(for conversationId: UUID) -> LanguageModelSession? {
        contexts[conversationId]?.conversationSession
    }

    func summarizerSession(for conversationId: UUID) -> LanguageModelSession? {
        contexts[conversationId]?.summarizerSession
    }

    func setConversationSession(
        _ session: LanguageModelSession,
        for conversationId: UUID
    ) {
        var context = contexts[conversationId] ?? Context()
        context.conversationSession = session
        contexts[conversationId] = context
    }

    func setSummarizerSession(
        _ session: LanguageModelSession,
        for conversationId: UUID
    ) {
        var context = contexts[conversationId] ?? Context()
        context.summarizerSession = session
        contexts[conversationId] = context
    }

    func clearSessions(for conversationId: UUID) {
        guard var context = contexts[conversationId] else { return }
        context.conversationSession = nil
        context.summarizerSession = nil
        if context.isEmpty() {
            contexts.removeValue(forKey: conversationId)
        } else {
            contexts[conversationId] = context
        }
    }

    /// Clears all in-memory runtime state for the conversation: cancels any active inference and drops sessions.
    func clearRuntime(conversationId: UUID) {
        guard var context = contexts[conversationId] else { return }
        context.task?.cancel()
        context.task = nil
        context.inferenceId = nil
        context.conversationSession = nil
        context.summarizerSession = nil
        if context.isEmpty() {
            contexts.removeValue(forKey: conversationId)
        } else {
            contexts[conversationId] = context
        }
    }
}
