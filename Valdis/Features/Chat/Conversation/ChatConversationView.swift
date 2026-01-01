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

    private struct ScrollMetrics: Equatable {
        var isAtBottom: Bool
        var contentOffsetY: CGFloat
        var contentWidth: CGFloat
        var contentHeight: CGFloat
        var contentInsets: EdgeInsets
    }
    
    @State private var statusHeight: CGFloat = 0
    @State private var proxy: ScrollViewProxy?
    @State private var scrollbarWidth: CGFloat = 0
    @State private var autoScroll: Bool = true
    @State private var wasStreaming: Bool = false
    @State private var latestMetrics: ScrollMetrics = .init(
        isAtBottom: false,
        contentOffsetY: 0,
        contentWidth: 0,
        contentHeight: 0,
        contentInsets: .init()
    )

    var body: some View {
        ScrollViewReader { proxy in
            content
                .onAppear { self.proxy = proxy }
        }
        .id(conversationId)
        .onChange(of: conversationId) { _, _ in
            wasStreaming = false
        }
        #if os(iOS)
            .hideKeyboardOnTap()
        #endif
        .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
            let bottomGap = geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
            let isAtBottom = bottomGap <= 8

            let contentWidth = geo.contentSize.width - geo.contentInsets.leading - geo.contentInsets.trailing
            return ScrollMetrics(
                isAtBottom: isAtBottom,
                contentOffsetY: geo.contentOffset.y,
                contentWidth: contentWidth,
                contentHeight: geo.contentSize.height,
                contentInsets: geo.contentInsets
            )
        } action: { _, metrics in
            latestMetrics = metrics
            scrollbarWidth = max(0, availableWidth - metrics.contentWidth)
        }
        if let message = bannerMessage {
            errorOverlay(message)
        }
    }

    var content: some View {
        List {
            ForEach(messages, id: \.id) { message in
                VStack {
                    ChatMessageRowView(
                        message: message,
                        isSpeaking: isSpeaking(message.id),
                        availableWidth: availableWidth,
                        onToggleSpeech: { onSpeechToggle(message) },
                        onEdit: { onEdit(message) }
                    )

                    if message.id == messages.last?.id {
                        ChatConversationStatusIndicator(
                            conversationState: conversationState,
                            isAwaitingResponse: isAwaitingResponse,
                            canRetry: canRetry,
                            onRetry: onRetry,
                            errorMessage: errorMessage
                        )
                    }
                }
                .appConversationMaxWidth()
                .opacity(message.id == editingMessageId ? 0.3 : 1)
                .listRowSeparator(.hidden)
                .listRowInsets(
                    .init(
                        top: 4,
                        leading: 16,
                        bottom: 0,
                        trailing: 8
                    )
                )
                .frame(minHeight: rowMinHeight(message), alignment: .top)
                .id(rowID(message))
            }
            .frame(maxWidth: .infinity)

            Color.clear
                .id(footerID)
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 1).onChanged { _ in
                autoScroll = false
            }
        )
        .onAppear {
            if isStreaming {
                wasStreaming = true
            }
            scrollToBottom(animated: false)
        }
        .task(id: isStreaming) {
            if isStreaming {
                wasStreaming = true
                scrollToBottom(animated: true)
            } else {
                guard wasStreaming, let lastMessage = messages.last, lastMessage.role == .assistant else { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy?.scrollTo(lastMessageId, anchor: .top)
                }
                wasStreaming = false
            }
        }
        .listStyle(.plain)
    }

    private func rowID(_ snapshot: MessageSnapshot) -> String {
        guard let lastMessage = messages.last, snapshot.id == lastMessage.id else {
            return snapshot.id.uuidString
        }
        return lastMessageId
    }
    
    private var footerID: String {
        "footer-\(messages.last?.id.uuidString ?? "")-\(conversationState)"
    }
    
    private var lastMessageId: String {
        "last-message-\(messages.last?.id.uuidString ?? "")-\(lastItemHeight)"
    }

    private func rowMinHeight(_ snapshot: MessageSnapshot) -> CGFloat {
        guard snapshot.id == messages.last?.id else { return 0 }
        guard conversationState == .idle || conversationState == .streaming else { return 0 }
        guard isStreaming || wasStreaming else { return 0 }
        return lastItemHeight
    }

    private var lastItemHeight: CGFloat {
        availableHeight - availableHeight / 4
    }

    private var isStreaming: Bool {
        isAwaitingResponse || conversationState == .streaming
    }

    private func performAutoScroll() {
        guard !wasStreaming else { return }
        scrollToBottom(animated: true)
    }

    private var availableHeightWithoutInsets: CGFloat {
        return availableHeight - (latestMetrics.contentInsets.top + latestMetrics.contentInsets.bottom)
    }

    private func scrollToBottom(
        animated: Bool = true,
        _ shouldScroll: @escaping () -> Bool = { true }
    ) {
        Task { @MainActor in
            guard shouldScroll() else { return }

            print("ZHOPA", "SCROLL")
            if animated {
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy?.scrollTo(footerID, anchor: .bottom)
                }
            } else {
                proxy?.scrollTo(footerID, anchor: .bottom)
            }
        }
    }

    private func handleMessagesChange(
        _ previous: [MessageSnapshot],
        _ current: [MessageSnapshot]
    ) {
        guard let latest = current.last else { return }

        if previous.last?.id != latest.id, latest.role == .user {
            autoScroll = false
        }

        guard autoScroll else { return }
        scrollToBottom(animated: false)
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
