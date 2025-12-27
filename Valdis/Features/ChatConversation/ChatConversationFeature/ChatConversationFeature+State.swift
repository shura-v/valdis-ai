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
    var isEditing: Bool {
        editingMessageId != nil
    }
}
