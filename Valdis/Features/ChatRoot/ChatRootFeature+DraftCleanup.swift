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
        let currentDraft = draftState.drafts[resolvedDraftKey] ?? .empty
        let cleanupIDs = cleanupIDsForEditCancel(currentDraft: currentDraft)
        let draftBackup = draftState.editingDraftBackup
        state.draftSession.setComposerDraft(draftBackup, for: resolvedDraftKey)

        state.conversation.editingMessage = nil
        state.draftSession.editingDraftBackup = .empty
        state.draftSession.shouldRestoreDraftOnCancel = true
        state.conversation.presentedError = nil

        return Array(cleanupIDs)
    }

}
