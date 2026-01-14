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

extension ChatConversationFeature.State {
    var activeDraftKey: ChatConversationFeature.DraftKey {
        if let conversationId = activeConversationId {
            return .existing(conversationId)
        }
        return .newConversation
    }

    var currentDraft: String {
        drafts[activeDraftKey] ?? ""
    }

    func draft(for conversationId: UUID?) -> String {
        let key: ChatConversationFeature.DraftKey = {
            if let conversationId {
                return .existing(conversationId)
            }
            return .newConversation
        }()
        return drafts[key] ?? ""
    }

    mutating func setDraft(_ draft: String, for key: ChatConversationFeature.DraftKey) {
        let trimmed = draft
        if trimmed.isEmpty {
            drafts.removeValue(forKey: key)
            return
        }
        drafts[key] = trimmed
    }

    mutating func clearDraft(for key: ChatConversationFeature.DraftKey) {
        drafts.removeValue(forKey: key)
    }
}
