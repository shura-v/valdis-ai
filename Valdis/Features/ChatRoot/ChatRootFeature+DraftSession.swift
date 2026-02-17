import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    @Reducer
    struct DraftSessionFeature {
        @ObservableState
        struct State: Equatable {
            struct PendingSendCleanup: Equatable {
                var sendRequestId: UUID
                var draftKey: ChatDraftKey
                var attachmentIDs: [UUID]
                var reboundIntakeJobIDs: [UUID]
                var shouldClearNewDraftOnAccept: Bool
            }

            var activeConversationId: UUID?
            var drafts: [ChatDraftKey: ComposerDraft] = [:]
            var editingDraftBackup: ComposerDraft = .empty
            var shouldClearNewDraftOnAccept = false
            var shouldRestoreDraftOnCancel = true
            var pendingSendCleanup: PendingSendCleanup?
        }

        @CasePathable
        enum Action: Equatable {
            case setActiveConversation(UUID?)
            case updateDraft(String)
            case addDraftAttachments([DraftAttachmentRef])
            case removeDraftAttachment(UUID)
            case clearDraftAttachments
            case beginEdit(draftBackup: String, draft: String)
        }

        var body: some ReducerOf<Self> {
            Reduce { state, action in
                switch action {
                case let .setActiveConversation(conversationId):
                    state.activeConversationId = conversationId
                    return .none

                case let .updateDraft(text):
                    state.updateDraftText(text, for: state.activeDraftKey)
                    return .none

                case let .addDraftAttachments(attachments):
                    state.addDraftAttachments(attachments, for: state.activeDraftKey)
                    return .none

                case let .removeDraftAttachment(attachmentId):
                    state.removeDraftAttachment(id: attachmentId, for: state.activeDraftKey)
                    return .none

                case .clearDraftAttachments:
                    state.clearDraftAttachments(for: state.activeDraftKey)
                    return .none

                case let .beginEdit(draftBackup, draft):
                    state.editingDraftBackup = .init(
                        text: draftBackup,
                        attachments: state.currentComposerDraft.attachments
                    )
                    state.shouldRestoreDraftOnCancel = true
                    state.setComposerDraft(
                        .init(text: draft, attachments: []),
                        for: state.activeDraftKey
                    )
                    return .none
                }
            }
        }
    }
}

extension ChatRootFeature.DraftSessionFeature.State {
    var activeDraftKey: ChatDraftKey {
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

    mutating func updateDraftText(_ text: String, for key: ChatDraftKey) {
        let existing = drafts[key] ?? .empty
        setComposerDraft(.init(text: text, attachments: existing.attachments), for: key)
    }

    mutating func setDraft(_ draft: String, for key: ChatDraftKey) {
        setComposerDraft(.init(text: draft, attachments: []), for: key)
    }

    mutating func setComposerDraft(
        _ draft: ComposerDraft,
        for key: ChatDraftKey
    ) {
        if draft.text.isEmpty && draft.attachments.isEmpty {
            drafts.removeValue(forKey: key)
            return
        }
        drafts[key] = draft
    }

    mutating func addDraftAttachments(
        _ attachments: [DraftAttachmentRef],
        for key: ChatDraftKey
    ) {
        guard attachments.isEmpty == false else { return }
        var draft = drafts[key] ?? .empty
        draft.attachments.append(contentsOf: attachments)
        setComposerDraft(draft, for: key)
    }

    mutating func removeDraftAttachment(
        id: UUID,
        for key: ChatDraftKey
    ) {
        var draft = drafts[key] ?? .empty
        draft.attachments.removeAll { $0.id == id }
        setComposerDraft(draft, for: key)
    }

    mutating func clearDraftAttachments(for key: ChatDraftKey) {
        var draft = drafts[key] ?? .empty
        draft.attachments.removeAll()
        setComposerDraft(draft, for: key)
    }

    mutating func clearDraft(for key: ChatDraftKey) {
        drafts.removeValue(forKey: key)
    }

    mutating func stagePendingSendCleanupForCurrentDraft(
        sendRequestId: UUID,
        reboundIntakeJobIDs: [UUID]
    ) {
        let draftKey = activeDraftKey
        let cleanup = PendingSendCleanup(
            sendRequestId: sendRequestId,
            draftKey: draftKey,
            attachmentIDs: currentComposerDraft.attachments.map(\.id),
            reboundIntakeJobIDs: reboundIntakeJobIDs,
            shouldClearNewDraftOnAccept: shouldClearNewDraftOnAccept
        )
        pendingSendCleanup = cleanup
        setDraft("", for: draftKey)
        if cleanup.shouldClearNewDraftOnAccept {
            clearDraft(for: .newConversation)
        }
        shouldClearNewDraftOnAccept = false
    }

    mutating func consumePendingSendCleanup() -> [UUID] {
        guard let pendingSendCleanup else { return [] }
        self.pendingSendCleanup = nil
        return pendingSendCleanup.attachmentIDs
    }

    mutating func appendPendingSendCleanupAttachments(
        sendRequestId: UUID,
        attachmentIDs: [UUID]
    ) -> Bool {
        guard attachmentIDs.isEmpty == false else { return true }
        guard var pending = pendingSendCleanup, pending.sendRequestId == sendRequestId else {
            return false
        }
        pending.attachmentIDs.append(contentsOf: attachmentIDs)
        pendingSendCleanup = pending
        return true
    }
}
