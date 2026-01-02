import ComposableArchitecture
import SwiftUI

struct ChatConversationView: View {
    let conversationId: UUID
    let messages: [MessageSnapshot]
    let errorMessage: String?
    let conversationState: ConversationState
    let isAwaitingResponse: Bool
    let availableWidth: CGFloat
    let canRetry: Bool
    let onRetry: () -> Void
    let isSpeaking: (UUID) -> Bool
    let onSpeechToggle: (MessageSnapshot) -> Void
    let editingMessageId: UUID?
    let onEdit: (MessageSnapshot) -> Void
    let historyPhase: ChatConversationFeature.State.HistoryPhase

    private struct ScrollMetrics: Equatable {
        var isAtBottom: Bool
        var contentOffsetY: CGFloat
        var contentWidth: CGFloat
        var contentHeight: CGFloat
        var contentInsets: EdgeInsets
        var containerWidth: CGFloat
        var containerHeight: CGFloat
        var scrollbarWidth: CGFloat
    }

    @State private var proxy: ScrollViewProxy?
    @State private var autoScrollWhenHistorySyncFinished: Bool = true
    @State private var wasStreaming: Bool = false
    @State private var latestMetrics: ScrollMetrics = .init(
        isAtBottom: false,
        contentOffsetY: 0,
        contentWidth: 0,
        contentHeight: 0,
        contentInsets: .init(),
        containerWidth: 0,
        containerHeight: 0,
        scrollbarWidth: 0
    )

    var body: some View {
        ScrollViewReader { proxy in
            content
                .onAppear { self.proxy = proxy }
        }
        .onAppear {
            wasStreaming = isStreaming
            autoScrollWhenHistorySyncFinished = true
            resetScrollMetrics()
        }
        .id(conversationId)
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
                contentInsets: geo.contentInsets,
                containerWidth: geo.containerSize.width,
                containerHeight: geo.containerSize.height,
                scrollbarWidth: availableWidth - contentWidth
            )
        } action: { previous, metrics in
            latestMetrics = metrics
            scrollToBottom(animated: false) {
                shouldStickToBottom(previous: previous, current: metrics)
            }
        }
        if let message = bannerMessage {
            errorOverlay(message)
        }
    }

    var content: some View {
        List {
            ForEach(messages, id: \.id) { message in
                let isLast = message.id == messages.last?.id

                VStack(spacing: 0) {
                    ChatMessageRowView(
                        message: message,
                        isSpeaking: isSpeaking(message.id),
                        availableWidth: latestMetrics.containerWidth,
                        onToggleSpeech: { onSpeechToggle(message) },
                        onEdit: { onEdit(message) },
                        isLast: isLast
                    )

                    if isLast {
                        ChatConversationStatusIndicator(
                            conversationState: conversationState,
                            isAwaitingResponse: isAwaitingResponse,
                            canRetry: canRetry,
                            onRetry: onRetry,
                            errorMessage: errorMessage
                        )
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(.none)
                .frame(
                    maxWidth: maxWidth,
                    alignment: .top
                )
                .opacity(message.id == editingMessageId ? 0.3 : 1)
                .id(message.id)
            }
            .padding(.leading, latestMetrics.scrollbarWidth)
            .padding(.trailing, 0)
            .frame(maxWidth: .infinity)
        }
        .listStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 1).onChanged { _ in
                autoScrollWhenHistorySyncFinished = false
            }
        )
        .onAppear {
            scrollToBottom(animated: false)
        }
        .task(id: historyPhase) {
            scrollToBottom(animated: false) {
                historyPhase == .idle && autoScrollWhenHistorySyncFinished
            }
        }
        .onChange(of: editingMessageId) {
            scrollToBottom {
                editingMessageId != nil
            }
        }
        .task(id: isStreaming) {
            if isStreaming {
                wasStreaming = true
                scrollToBottom(animated: true)
            } else {
                guard wasStreaming else { return }
                scrollToBottom(anchor: .top) {
                    messages.last?.role == .assistant
                }
                wasStreaming = false
            }
        }
    }

    private var maxWidth: CGFloat {
        let scrollbarWidth = latestMetrics.scrollbarWidth
        guard scrollbarWidth < 50, latestMetrics.contentWidth > 50 else { return .infinity }
        return min(960, latestMetrics.contentWidth) - (scrollbarWidth > 0 ? scrollbarWidth * 2 : 34)
    }

    private var isStreaming: Bool {
        isAwaitingResponse || conversationState == .streaming
    }

    private func resetScrollMetrics() {
        latestMetrics = ScrollMetrics(
            isAtBottom: false,
            contentOffsetY: 0,
            contentWidth: 0,
            contentHeight: 0,
            contentInsets: .init(),
            containerWidth: 0,
            containerHeight: 0,
            scrollbarWidth: 0
        )
    }

    private func scrollToBottom(
        animated: Bool = true,
        anchor: UnitPoint = .bottom,
        _ shouldScroll: @escaping () -> Bool = { true }
    ) {
        Task { @MainActor in
            let lastMessageId = messages.last?.id
            guard let id = lastMessageId, shouldScroll() else { return }

            if animated {
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy?.scrollTo(id, anchor: anchor)
                }
            } else {
                proxy?.scrollTo(id, anchor: anchor)
            }
        }
    }

    private func shouldStickToBottom(
        previous: ScrollMetrics,
        current: ScrollMetrics
    ) -> Bool {
        guard previous.isAtBottom else { return false }

        let containerChanged =
            previous.containerHeight != current.containerHeight
            || previous.containerWidth != current.containerWidth
        let insetsChanged = previous.contentInsets != current.contentInsets
        return containerChanged || insetsChanged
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
            .frame(maxWidth: maxWidth)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
    }
}
