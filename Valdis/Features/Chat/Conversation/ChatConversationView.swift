import ComposableArchitecture
import SwiftUI

struct ChatConversationView: View {
    let conversationId: UUID
    let messages: [MessageSnapshot]
    let errorMessage: String?
    let conversationState: ConversationState
    let isAwaitingResponse: Bool
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let canRetry: Bool
    let onRetry: () -> Void
    let isSpeaking: (UUID) -> Bool
    let onSpeechToggle: (MessageSnapshot) -> Void
    let editingMessageId: UUID?
    let onEdit: (MessageSnapshot) -> Void

    @State private var scrollPosition: ScrollPosition = .init()

    init(
        conversationId: UUID,
        messages: [MessageSnapshot],
        errorMessage: String?,
        conversationState: ConversationState,
        isAwaitingResponse: Bool,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        canRetry: Bool,
        onRetry: @escaping () -> Void,
        isSpeaking: @escaping (UUID) -> Bool,
        onSpeechToggle: @escaping (MessageSnapshot) -> Void,
        editingMessageId: UUID?,
        onEdit: @escaping (MessageSnapshot) -> Void
    ) {
        self.conversationId = conversationId
        self.messages = messages
        self.errorMessage = errorMessage
        self.conversationState = conversationState
        self.isAwaitingResponse = isAwaitingResponse
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.canRetry = canRetry
        self.onRetry = onRetry
        self.isSpeaking = isSpeaking
        self.onSpeechToggle = onSpeechToggle
        self.editingMessageId = editingMessageId
        self.onEdit = onEdit
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                content
                    .overlayScrollbars()
            }
            .id(conversationId)
            .defaultScrollAnchor(.bottom)
            .scrollPosition($scrollPosition)
            
            if let message = bannerMessage {
                errorOverlay(message)
            }
        }
        #if os(iOS)
            .hideKeyboardOnTap()
        #endif
    }

    var content: some View {
        VStack {
            ForEach(messages, id: \.id) { message in
                VStack {
                    ChatMessageRowView(
                        message: message,
                        isSpeaking: isSpeaking(message.id),
                        availableWidth: availableWidth,
                        onToggleSpeech: { onSpeechToggle(message) },
                        onEdit: { onEdit(message) }
                    )
                    .opacity(message.id == editingMessageId ? 0.3 : 1)
                    
                    if message == messages.last {
                        ChatConversationStatusIndicator(
                            conversationState: conversationState,
                            isAwaitingResponse: isAwaitingResponse,
                            availableHeight: availableHeight,
                            canRetry: canRetry,
                            onRetry: onRetry,
                            scrollToBottom: scrollToBottom,
                            errorMessage: errorMessage
                        )
                        .animation(.easeInOut(duration: 0.3), value: conversationState)
                        .animation(.easeInOut(duration: 0.3), value: isAwaitingResponse)
                    }
                }
                .appConversationMaxWidth()
                .frame(alignment: .center)
                .id(message.id)
            }
            .frame(maxWidth: .infinity)
            .appConversationPaddingHorizontal()
            .id(conversationId)
        }
    }

    private func scrollToBottom() {
        withAnimation(.easeInOut(duration: 0.3)) {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private var bannerMessage: String? {
        guard let errorMessage, errorMessage.isEmpty == false else {
            return nil
        }
        return errorMessage
    }

    private func errorOverlay(_ message: String) -> some View {
        ChatBannerView(message: message)
            .appConversationPaddingHorizontal()
            .appConversationMaxWidth()
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
    }
}
