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
    private func cleanupIDsForNewDraftCancel(currentDraft: ComposerDraft) -> Set<UUID> {
        Set(currentDraft.attachments.map(\.id))
            .union(currentDraft.markedDeleted)
    }

    private func cleanupIDsForEditCancel(currentDraft: ComposerDraft) -> Set<UUID> {
        let currentAttachmentIDs = Set(currentDraft.attachments.map(\.id))
        let initialAttachmentIDs = Set(currentDraft.initialAttachments)
        return currentAttachmentIDs.subtracting(initialAttachmentIDs)
            .union(currentDraft.markedDeleted.subtracting(initialAttachmentIDs))
    }

    func cancelEditAndCollectCleanupAttachmentIDs(
        state: inout State,
        draftKey: ChatDraftKey? = nil
    ) -> [UUID] {
        let draftState = state.draftSession
        let resolvedDraftKey = draftKey ?? draftState.activeDraftKey
        let shouldRestoreDraft = draftState.shouldRestoreDraftOnCancel
        let currentDraft = draftState.drafts[resolvedDraftKey] ?? .empty
        var cleanupIDs = cleanupIDsForEditCancel(currentDraft: currentDraft)
        if shouldRestoreDraft == false {
            cleanupIDs.formUnion(
                cleanupIDsForNewDraftCancel(currentDraft: draftState.editingDraftBackup)
            )
        }

        if shouldRestoreDraft {
            let draftBackup = draftState.editingDraftBackup
            state.draftSession.setComposerDraft(draftBackup, for: resolvedDraftKey)
        } else {
            state.draftSession.setDraft("", for: resolvedDraftKey)
        }

        state.conversation.editingMessage = nil
        state.draftSession.editingDraftBackup = .empty
        state.draftSession.shouldRestoreDraftOnCancel = true
        state.conversation.presentedError = nil

        return Array(cleanupIDs)
    }

}
