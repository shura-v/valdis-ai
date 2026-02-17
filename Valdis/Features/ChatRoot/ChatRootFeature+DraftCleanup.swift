import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    func cleanupDraftAttachmentsEffect(ids: [UUID]) -> Effect<Action> {
        guard ids.isEmpty == false else { return .none }
        return .run { [ids, storageClient] _ in
            do {
                try await storageClient.draftAttachments.deleteManyWithFiles(ids)
            } catch {
                // Ignore cleanup failures; orphan sweeper/next cleanup pass can recover.
            }
        }
    }
}

extension ChatRootFeature {
    func cancelEditAndCollectCleanupAttachmentIDs(
        state: inout State
    ) -> [UUID] {
        let draftState = state.draftSession
        let draftKey = draftState.activeDraftKey
        let shouldRestoreDraft = draftState.shouldRestoreDraftOnCancel
        let currentDraftAttachmentIDs = Set((draftState.drafts[draftKey] ?? .empty).attachments.map(\.id))
        let backupAttachmentIDs = Set(draftState.editingDraftBackup.attachments.map(\.id))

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

        if shouldRestoreDraft {
            return Array(currentDraftAttachmentIDs.subtracting(backupAttachmentIDs))
        }
        return Array(currentDraftAttachmentIDs.union(backupAttachmentIDs))
    }
}
