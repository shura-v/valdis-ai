import Foundation

actor ResponseContextStore {
    struct Context {
        let responseId: String
        let conversationId: UUID
        let userMessageId: UUID
        let assistantMessageId: UUID
        var task: Task<Void, Never>?
    }

    private var contextsByConversation: [UUID: Context] = [:]
    private var conversationByResponse: [String: UUID] = [:]

    func store(responseId: String, conversationId: UUID, userMessageId: UUID, assistantMessageId: UUID) {
        let ctx = Context(
            responseId: responseId,
            conversationId: conversationId,
            userMessageId: userMessageId,
            assistantMessageId: assistantMessageId,
            task: nil
        )
        contextsByConversation[conversationId] = ctx
        conversationByResponse[responseId] = conversationId
    }

    func attachTask(responseId: String, task: Task<Void, Never>) {
        guard let conversationId = conversationByResponse[responseId], var context = contextsByConversation[conversationId] else {
            task.cancel()
            return
        }
        context.task = task
        contextsByConversation[conversationId] = context
    }

    func context(for conversationId: UUID) -> Context? {
        contextsByConversation[conversationId]
    }

    func context(responseId: String) -> Context? {
        guard let conversationId = conversationByResponse[responseId] else { return nil }
        return contextsByConversation[conversationId]
    }

    func cancel(responseId: String) {
        guard let conversationId = conversationByResponse[responseId], let context = contextsByConversation[conversationId] else {
            return
        }
        context.task?.cancel()
        contextsByConversation[conversationId] = context
    }

    @discardableResult
    func remove(responseId: String) -> Context? {
        guard let conversationId = conversationByResponse.removeValue(forKey: responseId) else { return nil }
        let context = contextsByConversation.removeValue(forKey: conversationId)
        context?.task?.cancel()
        return context
    }

    @discardableResult
    func remove(conversationId: UUID) -> Context? {
        if let context = contextsByConversation.removeValue(forKey: conversationId) {
            conversationByResponse.removeValue(forKey: context.responseId)
            context.task?.cancel()
            return context
        }
        return nil
    }
}
