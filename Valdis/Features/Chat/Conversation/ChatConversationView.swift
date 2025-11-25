import ComposableArchitecture
import SwiftUI

struct ChatConversationView: View {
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
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var proxy: ScrollViewProxy?
    @State private var lastRenderedMessageID: UUID?

    init(
        messages: [MessageSnapshot],
        errorMessage: String?,
        conversationState: ConversationState,
        isAwaitingResponse: Bool,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        canRetry: Bool,
        onRetry: @escaping () -> Void,
        isSpeaking: @escaping (UUID) -> Bool,
        onSpeechToggle: @escaping (MessageSnapshot) -> Void
    ) {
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
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        content
                            .id(Self.bottomAnchor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)

                    #if os(iOS)
                        .hideKeyboardOnTap()
                    #else
                        .overlayScrollbars()
                    #endif
                }
                .onAppear {
                    self.proxy = proxy
                    lastRenderedMessageID = latestVisibleMessageID
                    scrollToBottom(animated: false)
                }
                .onChange(of: latestVisibleMessageID) { _, newValue in
                    guard conversationState != .streaming else { return }
                    guard lastRenderedMessageID != newValue else { return }
                    lastRenderedMessageID = newValue
                    scrollToBottom(animated: true)
                }
            }

            if let message = bannerMessage {
                errorOverlay(message)
            }
        }
    }

    var content: some View {
        VStack(spacing: 8) {
            messageList
        }
        .padding(.bottom, bannerMessage == nil ? 0 : 72)
        .appConversationMaxWidth()
        .appConversationPaddingHorizontal()
    }

    private var messageList: some View {
        VStack(spacing: 0) {
            ForEach(messages, id: \.id) { message in
                ChatMessageRowView(
                    message: message,
                    containerWidth: availableWidth,
                    isSpeaking: isSpeaking(message.id),
                    onToggleSpeech: {
                        onSpeechToggle(message)
                    }
                )
                .id(message.id)
            }

            ChatConversationStatusIndicator(
                conversationState: conversationState,
                isAwaitingResponse: isAwaitingResponse,
                availableHeight: availableHeight,
                canRetry: canRetry,
                onRetry: onRetry,
                scrollToBottom: { scrollToBottom(animated: true) }
            )
            .animation(.easeInOut(duration: 0.3), value: conversationState)
            .animation(.easeInOut(duration: 0.3), value: isAwaitingResponse)
        }
    }

    private func scrollToBottom(animated: Bool = true) {
        guard let proxy else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
        }
    }

    private var latestVisibleMessageID: UUID? {
        messages.last?.id
    }

    private var bannerMessage: String? {
        guard let errorMessage, errorMessage.isEmpty == false else {
            return nil
        }
        return errorMessage
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
            Text(message)
            Spacer()
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .foregroundStyle(.red)
        .font(.system(size: 15))
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.thinMaterial)
        )
    }

    private func errorOverlay(_ message: String) -> some View {
        errorBanner(message)
            .appConversationPaddingHorizontal()
            .appConversationMaxWidth()
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
    }
}
