import ComposableArchitecture
import SwiftData
import SwiftUI

struct ChatConversationTCARenderer: View {
    let conversationId: UUID
    let errorMessage: String?
    let presentedAppError: AppError?
    let provider: ProviderSnapshot?
    let isAwaitingResponse: Bool
    let isSessionConnected: Bool
    let availableWidth: CGFloat
    let allowRetryAction: Bool
    let onRetry: () -> Void
    /// TTS playback state/actions.
    let speechStore: StoreOf<ChatSpeechFeature>
    /// STT recording/transcription state/actions.
    let audioStore: StoreOf<ChatAudioFeature>
    let surface: ChatSurface
    let editingMessageId: UUID?
    let isEditEnabled: Bool
    let onEdit: (MessageSnapshot) -> Void
    let historyPhase: ChatConversationFeature.State.HistoryPhase
    let activeToolDisplayNames: [String]

    @Environment(\.modelContext) private var modelContext
    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]

    init(
        conversationId: UUID,
        errorMessage: String?,
        presentedAppError: AppError? = nil,
        provider: ProviderSnapshot? = nil,
        isAwaitingResponse: Bool,
        isSessionConnected: Bool,
        availableWidth: CGFloat,
        allowRetryAction: Bool,
        onRetry: @escaping () -> Void,
        speechStore: StoreOf<ChatSpeechFeature>,
        audioStore: StoreOf<ChatAudioFeature>,
        surface: ChatSurface,
        editingMessageId: UUID?,
        isEditEnabled: Bool,
        onEdit: @escaping (MessageSnapshot) -> Void,
        historyPhase: ChatConversationFeature.State.HistoryPhase,
        activeToolDisplayNames: [String]
    ) {
        self.conversationId = conversationId
        self.errorMessage = errorMessage
        self.presentedAppError = presentedAppError
        self.provider = provider
        self.isAwaitingResponse = isAwaitingResponse
        self.isSessionConnected = isSessionConnected
        self.availableWidth = availableWidth
        self.allowRetryAction = allowRetryAction
        self.onRetry = onRetry
        self.speechStore = speechStore
        self.audioStore = audioStore
        self.surface = surface
        self.editingMessageId = editingMessageId
        self.isEditEnabled = isEditEnabled
        self.onEdit = onEdit
        self.historyPhase = historyPhase
        self.activeToolDisplayNames = activeToolDisplayNames
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: chatMessageSortDescriptors
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
        let conversationAppErrorCode = conversation.first?.lastAppErrorCode
        let storedErrorMessage = conversation.first?.lastErrorMessage
        let resolvedErrorMessage: String? = {
            if let message = errorMessage, message.isEmpty == false {
                return message
            }
            if case .error = conversationState,
               let storedErrorMessage,
               storedErrorMessage.isEmpty == false {
                return storedErrorMessage
            }
            return nil
        }()
        let bannerMessage: String? = {
            guard let message = errorMessage,
                  message.isEmpty == false else { return nil }
            return message
        }()
        let snapshots = mergeChatMessages(durable: messages)

        let visibleSnapshots = snapshots.filter { $0.isDeleted == false && $0.kind == .chat }
        let isEditing = editingMessageId != nil
        let lastVisibleMessage = visibleSnapshots.last
        let isLastUserMessage = lastVisibleMessage?.role == .user
        let allowsPlaceholderRetry: Bool = {
            guard isAwaitingResponse == false else { return false }
            switch conversationState {
            case .streaming:
                return false
            case .idle, .error:
                return true
            }
        }()
        let canRetry = isEditing ? false : allowRetryAction && allowsPlaceholderRetry && isLastUserMessage
        let visibleMessages: [MessageSnapshot]
        if let editingMessageId, let index = visibleSnapshots.firstIndex(where: { $0.id == editingMessageId }) {
            visibleMessages = Array(visibleSnapshots.prefix(through: index))
        } else {
            visibleMessages = visibleSnapshots
        }
        let messageAttachmentPreviewItemsByMessageID: [UUID: [AttachmentPreviewItem]] = {
            let attachmentIDs = Set(visibleMessages.flatMap(\.attachmentIDs))
            guard attachmentIDs.isEmpty == false,
                  let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false)
            else {
                return [:]
            }
            let attachments = Self.fetchAttachments(
                conversationId: conversationId,
                attachmentIDs: attachmentIDs,
                modelContext: modelContext
            )
            return Self.resolveMessageAttachmentPreviewItems(
                messages: visibleMessages,
                attachments: attachments,
                rootURL: rootURL
            )
        }()
        let durableIds = Set(messages.map(\.id))
        let speechState = (speechStore.status, speechStore.errorMessage)
        let isAssistantSpeaking = speechState.0 == .speaking
        let audioError = audioStore.error
        let speechError = speechState.1
        let audioStatusMessage = audioStore.microphoneStatusMessage
        let isAudioStarting = audioStore.isStarting
        let isAudioStopping = audioStore.isStopping
        let isAudioRecording = audioStore.isRecording

        return ChatConversationView(
            conversationId: conversationId,
            messages: visibleMessages,
            messageAttachmentPreviewItemsByMessageID: messageAttachmentPreviewItemsByMessageID,
            bannerMessage: bannerMessage,
            errorMessage: resolvedErrorMessage,
            presentedAppError: presentedAppError,
            provider: provider,
            conversationAppErrorCode: conversationAppErrorCode,
            conversationState: conversationState,
            isAwaitingResponse: isAwaitingResponse,
            isSessionConnected: isSessionConnected,
            availableWidth: availableWidth,
            canRetry: canRetry,
            onRetry: onRetry,
            isSpeaking: isSpeaking(_:),
            onSpeechToggle: toggleSpeech(_:),
            editingMessageId: editingMessageId,
            isEditEnabled: isEditEnabled,
            onEdit: { message in
                guard durableIds.contains(message.id) else { return }
                onEdit(message)
            },
            historyPhase: historyPhase,
            audioErrorMessage: audioError ?? speechError,
            audioStatusMessage: audioStatusMessage,
            isAudioStarting: isAudioStarting,
            isAudioStopping: isAudioStopping,
            isAudioRecording: isAudioRecording,
            isAssistantSpeaking: isAssistantSpeaking,
            onDismissAudioError: {
                if audioError != nil {
                    audioStore.send(.dismissError)
                } else if speechError != nil {
                    speechStore.send(.dismissError)
                }
            },
            activeToolDisplayNames: activeToolDisplayNames
        )
    }

    static func resolveMessageAttachmentPreviewItems(
        messages: [MessageSnapshot],
        attachments: [Attachment],
        rootURL: URL
    ) -> [UUID: [AttachmentPreviewItem]] {
        let byID = Dictionary(attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var itemsByMessageID: [UUID: [AttachmentPreviewItem]] = [:]
        itemsByMessageID.reserveCapacity(messages.count)
        for message in messages {
            let items: [AttachmentPreviewItem] = message.attachmentIDs.compactMap { id -> AttachmentPreviewItem? in
                guard let attachment = byID[id],
                      attachment.originalRelativePath.isEmpty == false
                else {
                    return nil
                }
                return AttachmentPreviewItem(
                    id: id,
                    url: rootURL.appendingPathComponent(attachment.originalRelativePath, isDirectory: false),
                    kind: attachment.kind
                )
            }
            if items.isEmpty == false {
                itemsByMessageID[message.id] = items
            }
        }
        return itemsByMessageID
    }

    private static func fetchAttachments(
        conversationId: UUID,
        attachmentIDs: Set<UUID>,
        modelContext: ModelContext
    ) -> [Attachment] {
        guard attachmentIDs.isEmpty == false else { return [] }
        let descriptor = FetchDescriptor<Attachment>(
            predicate: #Predicate<Attachment> { attachment in
                attachment.conversationId == conversationId
            }
        )
        let attachments = (try? modelContext.fetch(descriptor)) ?? []
        return attachments.filter { attachmentIDs.contains($0.id) }
    }

    private func isSpeaking(_ messageID: UUID) -> Bool {
        speechStore.playbackKey.messageID == messageID && speechStore.status != .idle
    }

    private func toggleSpeech(_ message: MessageSnapshot) {
        guard message.role == .assistant else { return }
        let speaking = isSpeaking(message.id)
        if speaking {
            speechStore.send(.stop)
        } else {
            let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { return }
            let key = PlaybackKey(
                conversationID: conversationId,
                surface: surface,
                messageID: message.id,
                text: trimmed
            )
            speechStore.send(.setPlaybackKey(key))
        }
    }
}
