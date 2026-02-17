import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    func cleanupAttachmentsEffect(ids: [UUID]) -> Effect<Action> {
        guard ids.isEmpty == false else { return .none }
        return .run { [ids, storageClient] _ in
            do {
                try await storageClient.attachments.deleteManyWithFiles(ids)
            } catch {
                // Ignore cleanup failures; orphan sweeper/next cleanup pass can recover.
            }
        }
    }
}

extension ChatRootFeature {
    private func cleanupIDsForDraftCancel(currentDraft: ComposerDraft) -> Set<UUID> {
        let currentAttachmentIDs = Set(currentDraft.attachments.map(\.id))
        let initialAttachmentIDs = Set(currentDraft.initialAttachments)
        return currentAttachmentIDs.subtracting(initialAttachmentIDs)
            .union(currentDraft.markedDeleted.subtracting(initialAttachmentIDs))
    }

    func cancelEditAndCollectCleanupAttachmentIDs(
        state: inout State
    ) -> [UUID] {
        let draftState = state.draftSession
        let draftKey = draftState.activeDraftKey
        let shouldRestoreDraft = draftState.shouldRestoreDraftOnCancel
        let currentDraft = draftState.drafts[draftKey] ?? .empty
        var cleanupIDs = cleanupIDsForDraftCancel(currentDraft: currentDraft)
        if shouldRestoreDraft == false {
            cleanupIDs.formUnion(draftState.editingDraftBackup.attachments.map(\.id))
        }

        if shouldRestoreDraft {
            let draftBackup = draftState.editingDraftBackup
            state.draftSession.setComposerDraft(draftBackup, for: draftKey)
        } else {
            state.draftSession.setDraft("", for: draftKey)
        }

        state.conversation.editingMessageId = nil
        state.draftSession.editingDraftBackup = .empty
        state.draftSession.shouldRestoreDraftOnCancel = true
        state.conversation.presentedError = nil

        return Array(cleanupIDs)
    }

    func discardEditAndCollectCleanupAttachmentIDs(
        state: inout State
    ) -> [UUID] {
        let draftState = state.draftSession
        let draftKey = draftState.activeDraftKey
        let currentDraft = draftState.drafts[draftKey] ?? .empty
        var cleanupIDs = cleanupIDsForDraftCancel(currentDraft: currentDraft)
        cleanupIDs.formUnion(draftState.editingDraftBackup.attachments.map(\.id))

        state.draftSession.setDraft("", for: draftKey)
        state.conversation.editingMessageId = nil
        state.draftSession.editingDraftBackup = .empty
        state.draftSession.shouldRestoreDraftOnCancel = true
        state.conversation.presentedError = nil

        return Array(cleanupIDs)
    }
}
