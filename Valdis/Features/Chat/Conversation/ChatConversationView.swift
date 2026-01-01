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
        var contentWidth: CGFloat
        var contentHeight: CGFloat
        var contentInsets: EdgeInsets
    }

    @State private var proxy: ScrollViewProxy?
    @State private var isAtBottom: Bool = false
    @State private var scrollbarWidth: CGFloat = 0

    @State private var latestMetrics: ScrollMetrics = .init(
        isAtBottom: false,
        contentWidth: 0,
        contentHeight: 0,
        contentInsets: .init()
    )
    @State private var settleScrollToken: UUID?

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
        ScrollViewReader { proxy in
            content
                .onAppear { self.proxy = proxy }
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
                contentWidth: contentWidth,
                contentHeight: geo.contentSize.height,
                contentInsets: geo.contentInsets
            )
        } action: { _, metrics in
            latestMetrics = metrics

            // Width compensation (e.g. scrollbars/gutters)
            isAtBottom = metrics.isAtBottom
            scrollbarWidth = max(0, availableWidth - metrics.contentWidth)
        }
        if let message = bannerMessage {
            errorOverlay(message)
        }
    }

    var content: some View {
        List {
            ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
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
                            canRetry: canRetry,
                            onRetry: onRetry,
                            errorMessage: errorMessage
                        )
                        .frame(minHeight: shouldScrollToBottom ? availableHeightWithoutInsets - 100 : 0)
                        .transition(streamingTransition)
                        .animation(.easeInOut(duration: 0.3), value: shouldScrollToBottom)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(
                    .init(
                        top: 4,
                        leading: scrollbarWidth + 8,
                        bottom: 4,
                        trailing: 8
                    )
                )
                .appConversationMaxWidth()
                .frame(alignment: .center)
                .id(rowID(for: message, isLast: index == messages.indices.last))
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            scrollToBottomAfterSettling()
        }
        .onChange(of: conversationId) {
            scrollToBottomAfterSettling()
        }
        .task(id: shouldScrollToBottom) {
            scrollToBottom()
        }
        .listStyle(.plain)
    }

    private func rowID(for message: MessageSnapshot, isLast: Bool) -> String {
        if shouldScrollToBottom && isLast {
            return "\(message.id.uuidString)-expanded"
        }
        return message.id.uuidString
    }

    private var streamingTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .bottom)),
            removal: .opacity.combined(with: .scale(scale: 0.8))
        )
    }

    private var availableHeightWithoutInsets: CGFloat {
        availableHeight - (latestMetrics.contentInsets.top + latestMetrics.contentInsets.bottom)
    }

    private var shouldScrollToBottom: Bool {
        isAwaitingResponse || conversationState == .streaming
    }

    private var lastRowID: String? {
        guard let last = messages.last else { return nil }
        return rowID(for: last, isLast: true)
    }

    private func scrollToBottom(animated: Bool = true) {
        guard let target = lastRowID else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy?.scrollTo(target, anchor: .bottom)
            }
        } else {
            proxy?.scrollTo(target, anchor: .bottom)
        }
    }

    private func scrollToBottomAfterSettling(maxAttempts: Int = 8) {
        let token = UUID()
        settleScrollToken = token

        Task { @MainActor in
            var lastHeight: CGFloat = -1

            // Try a few times while content height is still changing (Markdown/images/layout).
            for attempt in 0..<maxAttempts {
                guard settleScrollToken == token else { return }

                // First attempt can be animated if you want, but by default we keep it non-animated to avoid jitter.
                scrollToBottom(animated: false)

                // Give SwiftUI time to finish layout; increase delay slightly for later attempts.
                let delayMs: UInt64
                switch attempt {
                case 0: delayMs = 0
                case 1: delayMs = 16
                case 2: delayMs = 32
                case 3: delayMs = 64
                default: delayMs = 120
                }
                if delayMs > 0 {
                    try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                } else {
                    await Task.yield()
                }

                let height = latestMetrics.contentHeight
                let atBottom = latestMetrics.isAtBottom
                let heightStable = abs(height - lastHeight) <= 0.5

                if atBottom && heightStable {
                    return
                }

                lastHeight = height
            }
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
