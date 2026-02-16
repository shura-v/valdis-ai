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

    var currentComposerDraft: ComposerDraft {
        drafts[activeDraftKey] ?? .empty
    }

    var currentDraft: String {
        currentComposerDraft.text
    }

    func composerDraft(for conversationId: UUID?) -> ComposerDraft {
        let key: ChatConversationFeature.DraftKey = {
            if let conversationId {
                return .existing(conversationId)
            }
            return .newConversation
        }()
        return drafts[key] ?? .empty
    }

    func draft(for conversationId: UUID?) -> String {
        composerDraft(for: conversationId).text
    }

    mutating func setDraft(_ draft: String, for key: ChatConversationFeature.DraftKey) {
        setComposerDraft(ComposerDraft(text: draft), for: key)
    }

    mutating func setComposerDraft(_ draft: ComposerDraft, for key: ChatConversationFeature.DraftKey) {
        if draft.text.isEmpty {
            drafts.removeValue(forKey: key)
            return
        }
        drafts[key] = draft
    }

    mutating func clearDraft(for key: ChatConversationFeature.DraftKey) {
        drafts.removeValue(forKey: key)
    }
}
