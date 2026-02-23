import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    func attachmentAlertEffect(_ error: AppError) -> Effect<Action> {
        .run { [alertClient] _ in
            await alertClient.present(
                AlertDescriptor(
                    title: error.summary,
                    message: error.recovery ?? ""
                )
            )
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

    func attachmentLimitAlertEffect() -> Effect<Action> {
        let error = AppError(code: .attachment(.maxCountExceeded), context: nil, details: nil, underlying: nil)
        return attachmentAlertEffect(error)
    }

    func attachmentUnsupportedByModelAlertEffect() -> Effect<Action> {
        let error = AppError(
            code: .attachment(.modelDoesNotSupportAttachments),
            context: nil,
            details: nil,
            underlying: nil
        )
        return attachmentAlertEffect(error)
    }

    func attachmentIntakeAlertEffect(
        source: AttachmentIntakeReport.Source,
        hasAdded: Bool
    ) -> Effect<Action> {
        let code: AppErrorCode = switch source {
        case .gallery:
            .attachment(hasAdded ? .galleryItemsSkipped : .noValidGalleryItems)
        case .fileImporter, .paste, .dragAndDrop:
            .attachment(hasAdded ? .fileItemsSkipped : .noValidFileItems)
        case .camera:
            .attachment(.cameraProcessingFailed)
        }
        let error = AppError(code: code, context: nil, details: nil, underlying: nil)
        return attachmentAlertEffect(error)
    }
}

extension ChatRootFeature {
    func consumeMarkedDeletedForUnsavedDraft(state: inout State) -> [UUID] {
        guard state.conversation.isEditing == false else { return [] }
        let draftKey = state.draftSession.activeDraftKey
        let draft = state.draftSession.drafts[draftKey] ?? .empty
        guard draft.attachments.isEmpty else { return [] }
        guard draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard draft.markedDeleted.isEmpty == false else { return [] }

        let cleanupIDs = Array(draft.markedDeleted)
        state.draftSession.setComposerDraft(
            .init(
                text: draft.text,
                attachments: draft.attachments,
                initialAttachments: draft.initialAttachments,
                markedDeleted: []
            ),
            for: draftKey
        )
        return cleanupIDs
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
        let currentDraft = draftState.drafts[resolvedDraftKey] ?? .empty
        let cleanupIDs = cleanupIDsForEditCancel(currentDraft: currentDraft)
        let draftBackup = draftState.editingDraftBackup
        state.draftSession.setComposerDraft(draftBackup, for: resolvedDraftKey)

        state.conversation.editingMessage = nil
        state.draftSession.editingDraftBackup = .empty
        state.draftSession.shouldRestoreDraftOnCancel = true
        state.conversation.presentedError = nil
        state.conversation.presentedAppError = nil

        return Array(cleanupIDs)
    }

    func consumeDraftAttachmentCleanupForDeletedConversation(
        state: inout State,
        conversationId: UUID
    ) -> [UUID] {
        let draftKey = ChatDraftKey.existing(conversationId)
        let draft = state.draftSession.drafts[draftKey] ?? .empty
        var cleanupIDs = Set(draft.attachments.map(\.id))
        cleanupIDs.formUnion(draft.markedDeleted)
        cleanupIDs.formUnion(state.draftSession.consumeSendCleanup(for: draftKey))
        state.draftSession.clearDraft(for: draftKey)

        if let editing = state.conversation.editingMessage,
           editing.conversationId == conversationId {
            cleanupIDs.formUnion(state.draftSession.editingDraftBackup.attachments.map(\.id))
            cleanupIDs.formUnion(state.draftSession.editingDraftBackup.markedDeleted)
            state.conversation.editingMessage = nil
            state.draftSession.editingDraftBackup = .empty
            state.draftSession.shouldRestoreDraftOnCancel = true
        }

        return Array(cleanupIDs)
    }

}
