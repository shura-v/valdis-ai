import Foundation

extension ChatConversationFeature.State {
    var provider: ProviderSnapshot? {
        sessionState?.provider
    }

    var shouldSyncHistory: Bool {
        guard let provider else { return true }
        return provider.conversationAuthority.isServerBacked
    }

    var isLocalProvider: Bool {
        provider?.conversationAuthority.isServerBacked == false
    }
}

extension ChatConversationFeature.State {
    var hasConnectedSession: Bool {
        if let sessionState {
            return sessionState.isConnected
        }
        return isSessionConnected
    }
}

extension ChatConversationFeature.State {
    var editingConversationId: UUID? {
        editingMessage?.conversationId
    }

    var editingMessageId: UUID? {
        guard let editingMessage else { return nil }
        guard editingMessage.conversationId == activeConversationId else { return nil }
        return editingMessage.messageId
    }
}

extension ChatConversationFeature.State {
    var isEditing: Bool {
        editingMessageId != nil
    }

    var isDraftMutationLocked: Bool {
        sendValidationState == .validating || editSubmissionPhase == .validating
    }
}
