import Foundation
import FoundationModels

actor ConversationRuntimeStore {
    struct Context {
        var inferenceId: UUID?
        var task: Task<Void, Never>?
        var runtime: ProviderRuntime?

        func hasActiveInference() -> Bool {
            inferenceId != nil
        }

        func isEmpty() -> Bool {
            inferenceId == nil
                && task == nil
                && (runtime?.isEmpty ?? true)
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

    func cancelInference(conversationId: UUID) {
        guard var context = contexts[conversationId] else { return }
        context.task?.cancel()
        context.task = nil
        context.inferenceId = nil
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
        context.task = nil
        updateContext(conversationId: conversationId, context: context)
        return true
    }

    func conversationSession(for conversationId: UUID) -> LanguageModelSession? {
        contexts[conversationId]?.runtime?.conversationSession
    }

    func summarizerSession(for conversationId: UUID) -> LanguageModelSession? {
        contexts[conversationId]?.runtime?.summarizerSession
    }

    func setConversationSession(
        _ session: LanguageModelSession,
        for conversationId: UUID
    ) {
        updateRuntime(for: conversationId) { runtime in
            runtime.setConversationSession(session)
        }
    }

    func setSummarizerSession(
        _ session: LanguageModelSession,
        for conversationId: UUID
    ) {
        updateRuntime(for: conversationId) { runtime in
            runtime.setSummarizerSession(session)
        }
    }

    func clearSessions(for conversationId: UUID) {
        guard var context = contexts[conversationId], var runtime = context.runtime else { return }
        runtime.clearSessions()
        context.runtime = runtime.isEmpty ? nil : runtime
        updateContext(conversationId: conversationId, context: context)
    }

    /// Clears all in-memory runtime state for the conversation: cancels any active inference and drops sessions.
    func clearRuntime(conversationId: UUID) {
        guard var context = contexts[conversationId] else { return }
        context.task?.cancel()
        context.task = nil
        context.inferenceId = nil
        context.runtime = nil
        updateContext(conversationId: conversationId, context: context)
    }

    private func updateRuntime(
        for conversationId: UUID,
        update: (inout ProviderRuntime) -> Void
    ) {
        var context = contexts[conversationId] ?? Context()
        var runtime = context.runtime ?? .apple(AppleRuntime())
        update(&runtime)
        context.runtime = runtime.isEmpty ? nil : runtime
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

enum ProviderRuntime {
    case apple(AppleRuntime)

    var isEmpty: Bool {
        switch self {
        case let .apple(runtime):
            return runtime.isEmpty
        }
    }

    var conversationSession: LanguageModelSession? {
        switch self {
        case let .apple(runtime):
            return runtime.conversationSession
        }
    }

    var summarizerSession: LanguageModelSession? {
        switch self {
        case let .apple(runtime):
            return runtime.summarizerSession
        }
    }

    mutating func setConversationSession(_ session: LanguageModelSession) {
        switch self {
        case var .apple(runtime):
            runtime.conversationSession = session
            self = .apple(runtime)
        }
    }

    mutating func setSummarizerSession(_ session: LanguageModelSession) {
        switch self {
        case var .apple(runtime):
            runtime.summarizerSession = session
            self = .apple(runtime)
        }
    }

    mutating func clearSessions() {
        switch self {
        case var .apple(runtime):
            runtime.clearSessions()
            self = .apple(runtime)
        }
    }
}

struct AppleRuntime {
    var conversationSession: LanguageModelSession?
    var summarizerSession: LanguageModelSession?

    var isEmpty: Bool {
        conversationSession == nil && summarizerSession == nil
    }

    mutating func clearSessions() {
        conversationSession = nil
        summarizerSession = nil
    }
}
