import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    func bindAttachmentsToMessageEffect(
        ids: [UUID],
        messageId: UUID
    ) -> Effect<Action> {
        guard ids.isEmpty == false else { return .none }
        return .run { [ids, messageId, storageClient] _ in
            do {
                let snapshots = try await storageClient.attachments.snapshots(ids)
                for snapshot in snapshots {
                    var updated = snapshot
                    updated = .init(
                        id: updated.id,
                        kind: updated.kind,
                        owner: .init(messageId: messageId),
                        mimeType: updated.mimeType,
                        width: updated.width,
                        height: updated.height,
                        byteSize: updated.byteSize,
                        sha256: updated.sha256,
                        originalRelativePath: updated.originalRelativePath,
                        previewRelativePath: updated.previewRelativePath,
                        createdAt: updated.createdAt,
                        caption: updated.caption
                    )
                    try await storageClient.attachments.upsert(updated)
                }
            } catch {
                // Ownership update is best-effort for now.
            }
        }
    }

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
    func cancelEditAndCollectCleanupAttachmentIDs(
        state: inout State
    ) -> [UUID] {
        let draftState = state.draftSession
        let draftKey = draftState.activeDraftKey
        let shouldRestoreDraft = draftState.shouldRestoreDraftOnCancel
        let currentAttachmentIDs = Set((draftState.drafts[draftKey] ?? .empty).attachments.map(\.id))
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
            return Array(currentAttachmentIDs.subtracting(backupAttachmentIDs))
        }
        return Array(currentAttachmentIDs.union(backupAttachmentIDs))
    }
}
