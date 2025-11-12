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
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var proxy: ScrollViewProxy?
    @State private var lastRenderedMessageID: UUID?

    var body: some View {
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
    }

    var content: some View {
        VStack(spacing: 8) {
            if let message = bannerMessage {
                errorBanner(message)
            }
            messageList
        }
        .appConversationMaxWidth()
        .appConversationPaddingHorizontal()
    }

    private var messageList: some View {
        VStack(spacing: 0) {
            let visibleMessages = messages.filter(shouldDisplayMessage)
            ForEach(visibleMessages, id: \.id) { message in
                ChatMessageRowView(
                    message: message,
                    containerWidth: availableWidth,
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

    private func shouldDisplayMessage(_ message: MessageSnapshot) -> Bool {
        return !message.text.isEmpty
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
        messages
            .filter(shouldDisplayMessage)
            .last?
            .id
    }

    private var bannerMessage: String? {
        if let errorMessage, errorMessage.isEmpty == false {
            return errorMessage
        }
        if case let .error(message) = conversationState {
            return message
        }
        return nil
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "xmark.octagon.fill")
            Text(message)
            Spacer()
        }
        .foregroundStyle(.red)
        .font(.system(size: 15))
    }
}
