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

    mutating func updateDraftText(_ text: String, for key: ChatConversationFeature.DraftKey) {
        let existing = drafts[key] ?? .empty
        setComposerDraft(ComposerDraft(text: text, attachments: existing.attachments), for: key)
    }

    mutating func setDraft(_ draft: String, for key: ChatConversationFeature.DraftKey) {
        setComposerDraft(ComposerDraft(text: draft, attachments: []), for: key)
    }

    mutating func setComposerDraft(_ draft: ComposerDraft, for key: ChatConversationFeature.DraftKey) {
        if draft.text.isEmpty && draft.attachments.isEmpty {
            drafts.removeValue(forKey: key)
            return
        }
        drafts[key] = draft
    }

    mutating func addDraftAttachments(
        _ attachments: [DraftAttachmentRef],
        for key: ChatConversationFeature.DraftKey
    ) {
        guard attachments.isEmpty == false else { return }
        var draft = drafts[key] ?? .empty
        draft.attachments.append(contentsOf: attachments)
        setComposerDraft(draft, for: key)
    }

    mutating func removeDraftAttachment(
        id: UUID,
        for key: ChatConversationFeature.DraftKey
    ) {
        var draft = drafts[key] ?? .empty
        draft.attachments.removeAll { $0.id == id }
        setComposerDraft(draft, for: key)
    }

    mutating func clearDraftAttachments(for key: ChatConversationFeature.DraftKey) {
        var draft = drafts[key] ?? .empty
        draft.attachments.removeAll()
        setComposerDraft(draft, for: key)
    }

    mutating func clearDraft(for key: ChatConversationFeature.DraftKey) {
        drafts.removeValue(forKey: key)
    }
}
