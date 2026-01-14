import ComposableArchitecture
import SwiftData
import SwiftUI

struct ChatConversationTCARenderer: View {
    let conversationId: UUID
    let errorMessage: String?
    let isAwaitingResponse: Bool
    let availableWidth: CGFloat
    let allowRetryAction: Bool
    let onRetry: () -> Void
    let speechStore: StoreOf<ChatSpeechFeature>
    let audioStore: StoreOf<ChatAudioFeature>
    let interaction: ChatInteractionMode
    let editingMessageId: UUID?
    let onEdit: (MessageSnapshot) -> Void
    let historyPhase: ChatConversationFeature.State.HistoryPhase
    let onConversationStateChange: (ConversationState, ConversationState) -> Void

    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]
    @Query private var tempMessages: [TempMessage]

    init(
        conversationId: UUID,
        errorMessage: String?,
        isAwaitingResponse: Bool,
        availableWidth: CGFloat,
        allowRetryAction: Bool,
        onRetry: @escaping () -> Void,
        speechStore: StoreOf<ChatSpeechFeature>,
        audioStore: StoreOf<ChatAudioFeature>,
        interaction: ChatInteractionMode,
        editingMessageId: UUID?,
        onEdit: @escaping (MessageSnapshot) -> Void,
        historyPhase: ChatConversationFeature.State.HistoryPhase,
        onConversationStateChange: @escaping (ConversationState, ConversationState) -> Void = { _, _ in }
    ) {
        self.conversationId = conversationId
        self.errorMessage = errorMessage
        self.isAwaitingResponse = isAwaitingResponse
        self.availableWidth = availableWidth
        self.allowRetryAction = allowRetryAction
        self.onRetry = onRetry
        self.speechStore = speechStore
        self.audioStore = audioStore
        self.interaction = interaction
        self.editingMessageId = editingMessageId
        self.onEdit = onEdit
        self.historyPhase = historyPhase
        self.onConversationStateChange = onConversationStateChange
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: chatMessageSortDescriptors
        )
        _tempMessages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: chatTempMessageSortDescriptors
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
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
        let snapshots = mergeChatMessages(
            durable: messages,
            temp: tempMessages
        )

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
        let durableIds = Set(messages.map(\.id))
        let speechState = speechStore.withState { ($0.status, $0.errorMessage) }
        let isAssistantSpeaking = speechState.0 == .speaking
        let audioError = audioStore.withState(\.error) ?? speechState.1
        let isAudioPreparing = audioStore.withState(\.isPreparing)

        return ChatConversationView(
            conversationId: conversationId,
            messages: visibleMessages,
            bannerMessage: bannerMessage,
            errorMessage: resolvedErrorMessage,
            conversationState: conversationState,
            isAwaitingResponse: isAwaitingResponse,
            availableWidth: availableWidth,
            canRetry: canRetry,
            onRetry: onRetry,
            isSpeaking: isSpeaking(_:),
            onSpeechToggle: toggleSpeech(_:),
            editingMessageId: editingMessageId,
            onEdit: { message in
                guard durableIds.contains(message.id) else { return }
                onEdit(message)
            },
            historyPhase: historyPhase,
            audioErrorMessage: audioError,
            isAudioPreparing: isAudioPreparing,
            isAssistantSpeaking: isAssistantSpeaking
        )
        .onChange(of: conversationState) { oldState, newState in
            onConversationStateChange(oldState, newState)
        }
    }

    private func isSpeaking(_ messageID: UUID) -> Bool {
        speechStore.withState { state in
            state.playbackKey.messageID == messageID && state.status != .idle
        }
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
                interaction: interaction,
                messageID: message.id,
                text: trimmed
            )
            speechStore.send(.setPlaybackKey(key))
        }
    }
}
