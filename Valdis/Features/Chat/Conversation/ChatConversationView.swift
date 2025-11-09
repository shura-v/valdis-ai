import SwiftUI

struct ChatConversationView: View {
    let messages: [MessageSnapshot]
    let assistantMode: ChatConversationFeature.State.Mode
    let conversationState: ConversationState
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let canRetry: Bool
    let onRetry: () -> Void
    private static let bottomAnchor = "chat-conversation-bottom-anchor"
    @State private var proxy: ScrollViewProxy?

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
            }
        }
    }

    var content: some View {
        VStack(spacing: 8) {
            if let message = errorMessage {
                errorBanner(message)
            }

            if assistantMode == .loading {
                loadingIndicator
            } else {
                messageList
            }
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
                availableHeight: availableHeight,
                canRetry: canRetry,
                onRetry: onRetry,
                scrollToBottom: scrollToBottom
            )
            .animation(.easeInOut(duration: 0.3), value: conversationState)
        }
        .onAppear {
            Task {
                proxy?.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
        }
    }

    private func shouldDisplayMessage(_ message: MessageSnapshot) -> Bool {
        return !message.text.isEmpty
    }

    private func scrollToBottom() {
        withAnimation(.easeInOut(duration: 0.3)) {
            proxy?.scrollTo(Self.bottomAnchor, anchor: .bottom)
        }
    }

    private var loadingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text("Loading conversation…")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 20)
    }

    private var errorMessage: String? {
        guard case let .error(message) = assistantMode else { return nil }
        return message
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
