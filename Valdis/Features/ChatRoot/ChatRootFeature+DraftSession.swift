import ComposableArchitecture
import Foundation

extension ChatRootFeature {
    @Reducer
    struct DraftSessionFeature {
        @ObservableState
        struct State: Equatable {
            enum SendWorkPhase: Equatable {
                case collecting
                case readyToSubmit
                case submitting
                case done
                case failed
            }

            struct SendWorkItem: Equatable {
                var id: UUID
                var draftKey: ChatDraftKey
                var attachmentIDs: [UUID]
                var reboundIntakeJobIDs: [UUID]
                var shouldClearNewDraftOnAccept: Bool
                var phase: SendWorkPhase
            }

            var activeConversationId: UUID?
            var drafts: [ChatDraftKey: ComposerDraft] = [:]
            var editingDraftBackup: ComposerDraft = .empty
            var shouldClearNewDraftOnAccept = false
            var shouldRestoreDraftOnCancel = true
            var sendWorkQueue: [SendWorkItem] = []
        }

        @CasePathable
        enum Action: Equatable {
            case setActiveConversation(UUID?)
            case updateDraft(String)
            case addAttachments([AttachmentRef])
            case removeAttachment(UUID)
            case clearAttachments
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

                case let .addAttachments(attachments):
                    state.addAttachments(attachments, for: state.activeDraftKey)
                    return .none

                case let .removeAttachment(attachmentId):
                    state.removeAttachment(id: attachmentId, for: state.activeDraftKey)
                    return .none

                case .clearAttachments:
                    state.clearAttachments(for: state.activeDraftKey)
                    return .none

                case let .beginEdit(draftBackup, draft):
                    let currentDraft = state.currentComposerDraft
                    // UX invariant: entering edit mode is only allowed from a plain composer draft.
                    // Review note: keep this assert to guarantee no pending deletion metadata is dropped.
                    assert(
                        currentDraft.initialAttachments.isEmpty && currentDraft.markedDeleted.isEmpty,
                        "beginEdit expects a plain draft without deferred attachment metadata"
                    )
                    state.editingDraftBackup = .init(
                        text: draftBackup,
                        attachments: currentDraft.attachments,
                        initialAttachments: currentDraft.initialAttachments,
                        markedDeleted: currentDraft.markedDeleted
                    )
                    state.shouldRestoreDraftOnCancel = true
                    state.setComposerDraft(
                        .init(
                            text: draft,
                            attachments: [],
                            initialAttachments: [],
                            markedDeleted: []
                        ),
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
        setComposerDraft(
            .init(
                text: text,
                attachments: existing.attachments,
                initialAttachments: existing.initialAttachments,
                markedDeleted: existing.markedDeleted
            ),
            for: key
        )
    }

    mutating func setDraft(_ draft: String, for key: ChatDraftKey) {
        setComposerDraft(.init(text: draft, attachments: []), for: key)
    }

    mutating func setComposerDraft(
        _ draft: ComposerDraft,
        for key: ChatDraftKey
    ) {
        if draft.text.isEmpty
            && draft.attachments.isEmpty
            && draft.initialAttachments.isEmpty
            && draft.markedDeleted.isEmpty {
            drafts.removeValue(forKey: key)
            return
        }
        drafts[key] = draft
    }

    mutating func addAttachments(
        _ attachments: [AttachmentRef],
        for key: ChatDraftKey
    ) {
        guard attachments.isEmpty == false else { return }
        var draft = drafts[key] ?? .empty
        let remainingSlots = max(0, ComposerDraft.maxAttachmentCount - draft.attachments.count)
        guard remainingSlots > 0 else { return }
        let accepted = Array(attachments.prefix(remainingSlots))
        let addedIDs = Set(accepted.map(\.id))
        if addedIDs.isEmpty == false {
            draft.markedDeleted.subtract(addedIDs)
        }
        draft.attachments.append(contentsOf: accepted)
        setComposerDraft(draft, for: key)
    }

    mutating func removeAttachment(
        id: UUID,
        for key: ChatDraftKey
    ) {
        var draft = drafts[key] ?? .empty
        let hadAttachment = draft.attachments.contains { $0.id == id }
        draft.attachments.removeAll { $0.id == id }
        if hadAttachment {
            draft.markedDeleted.insert(id)
        }
        setComposerDraft(draft, for: key)
    }

    mutating func clearAttachments(for key: ChatDraftKey) {
        var draft = drafts[key] ?? .empty
        for attachment in draft.attachments {
            draft.markedDeleted.insert(attachment.id)
        }
        draft.attachments.removeAll()
        setComposerDraft(draft, for: key)
    }

    mutating func clearDraft(for key: ChatDraftKey) {
        drafts.removeValue(forKey: key)
    }

    mutating func stagePendingSendCleanupForCurrentDraft(
        sendRequestId: UUID,
        reboundIntakeJobIDs: [UUID],
        attachmentIDs: [UUID]? = nil
    ) {
        let draftKey = activeDraftKey
        let stagedAttachmentIDs = attachmentIDs ?? currentComposerDraft.attachments.map(\.id)
        let item = SendWorkItem(
            id: sendRequestId,
            draftKey: draftKey,
            attachmentIDs: stagedAttachmentIDs,
            reboundIntakeJobIDs: reboundIntakeJobIDs,
            shouldClearNewDraftOnAccept: shouldClearNewDraftOnAccept,
            phase: reboundIntakeJobIDs.isEmpty ? .readyToSubmit : .collecting
        )
        sendWorkQueue.append(item)
        setDraft("", for: draftKey)
        if item.shouldClearNewDraftOnAccept {
            clearDraft(for: .newConversation)
        }
        shouldClearNewDraftOnAccept = false
    }

    mutating func consumeSendCleanup(count: Int) -> [UUID] {
        guard count > 0, sendWorkQueue.isEmpty == false else { return [] }
        let consumeCount = min(count, sendWorkQueue.count)
        let consumed = sendWorkQueue.prefix(consumeCount)
        sendWorkQueue.removeFirst(consumeCount)
        return consumed.flatMap(\.attachmentIDs)
    }

    mutating func consumeSendCleanup(for draftKey: ChatDraftKey) -> [UUID] {
        guard sendWorkQueue.isEmpty == false else { return [] }
        let ids = sendWorkQueue
            .filter { $0.draftKey == draftKey }
            .flatMap(\.attachmentIDs)
        sendWorkQueue.removeAll { $0.draftKey == draftKey }
        return ids
    }

    mutating func consumeAllSendCleanup() -> [UUID] {
        consumeSendCleanup(count: sendWorkQueue.count)
    }

    mutating func appendPendingSendCleanupAttachments(
        sendRequestId: UUID,
        attachmentIDs: [UUID]
    ) -> Bool {
        guard attachmentIDs.isEmpty == false else { return true }
        guard let index = sendWorkQueue.firstIndex(where: { $0.id == sendRequestId }) else {
            return false
        }
        sendWorkQueue[index].attachmentIDs.append(contentsOf: attachmentIDs)
        return true
    }

    mutating func markSendWorkIntakeJobCompleted(
        sendRequestId: UUID,
        jobId: UUID
    ) {
        guard let index = sendWorkQueue.firstIndex(where: { $0.id == sendRequestId }) else {
            return
        }
        guard sendWorkQueue[index].phase == .collecting else { return }
        sendWorkQueue[index].reboundIntakeJobIDs.removeAll { $0 == jobId }
        if sendWorkQueue[index].reboundIntakeJobIDs.isEmpty {
            sendWorkQueue[index].phase = .readyToSubmit
        }
    }

    mutating func clearSendWorkQueue() {
        sendWorkQueue.removeAll()
    }

    mutating func rebindDraftKey(from source: ChatDraftKey, to target: ChatDraftKey) {
        guard source != target else { return }
        if let draft = drafts.removeValue(forKey: source) {
            drafts[target] = draft
        }
        for index in sendWorkQueue.indices where sendWorkQueue[index].draftKey == source {
            sendWorkQueue[index].draftKey = target
        }
    }
}
