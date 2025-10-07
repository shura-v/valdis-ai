import Foundation

actor ResponseContextStore {
    struct Context {
        let conversationId: UUID
        let responseId: String
        let assistantMessageId: UUID
        let userMessageId: UUID
        var task: Task<Void, Never>?
    }

    private var contextsByConversation: [UUID: Context] = [:]
    private var responseToConversation: [String: UUID] = [:]

    func set(_ context: Context) {
        contextsByConversation[context.conversationId] = context
        responseToConversation[context.responseId] = context.conversationId
    }

    func context(for conversationId: UUID) -> Context? {
        contextsByConversation[conversationId]
    }

    func context(forResponse responseId: String) -> Context? {
        guard let conversationId = responseToConversation[responseId] else { return nil }
        return contextsByConversation[conversationId]
    }

    func clear(conversationId: UUID) -> Context? {
        if let context = contextsByConversation.removeValue(forKey: conversationId) {
            responseToConversation.removeValue(forKey: context.responseId)
            return context
        }
        return nil
    }

    func clear(responseId: String) -> Context? {
        guard let conversationId = responseToConversation.removeValue(forKey: responseId) else { return nil }
        return contextsByConversation.removeValue(forKey: conversationId)
    }

    func setTask(_ task: Task<Void, Never>, for responseId: String) {
        guard let conversationId = responseToConversation[responseId], var context = contextsByConversation[conversationId] else { return }
        context.task = task
        contextsByConversation[conversationId] = context
    }
}
