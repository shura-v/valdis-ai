import ComposableArchitecture
import SwiftUI

struct ChatConversationView: View {
    let conversationId: UUID
    let messages: [MessageSnapshot]
    let messageAttachmentPreviewItemsByMessageID: [UUID: [AttachmentPreviewItem]]
    let bannerMessage: String?
    let errorMessage: String?
    var presentedAppError: AppError? = nil
    var provider: ProviderSnapshot? = nil
    let conversationAppErrorCode: AppErrorCode?
    let conversationState: ConversationState
    let isAwaitingResponse: Bool
    let isSessionConnected: Bool
    let canRetry: Bool
    let onRetry: () -> Void
    let isSpeaking: (UUID) -> Bool
    let onSpeechToggle: (MessageSnapshot) -> Void
    let editingMessageId: UUID?
    let isEditEnabled: Bool
    let onEdit: (MessageSnapshot) -> Void
    let historyPhase: ChatConversationFeature.State.HistoryPhase
    let audioErrorMessage: String?
    let audioStatusMessage: String?
    let isAudioStarting: Bool
    let isAudioStopping: Bool
    let isAudioRecording: Bool
    let isAssistantSpeaking: Bool
    let onDismissAudioError: (() -> Void)?
    let activeToolDisplayNames: [String]

    private struct ScrollMetrics: Equatable {
        var isAtBottom: Bool
        var containerSize: CGSize
        var contentInsets: EdgeInsets
        var contentWidth: CGFloat
    }

    @State private var proxy: ScrollViewProxy?
    @State private var autoScrollWhenHistorySyncFinished: Bool = true
    @State private var wasStreaming: Bool = false
    @State private var isPreparingLong: Bool = false
    #if os(macOS)
        @State private var availableWidth: CGFloat = 0
        @State private var contentWidth: CGFloat = 0
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            content
                .onAppear { self.proxy = proxy }
        }
        .onAppear {
            wasStreaming = isStreaming
            autoScrollWhenHistorySyncFinished = true
        }
        .id(conversationId)
        .overlay(alignment: .bottom) {
            if let banner = bannerContent {
                statusOverlay(banner)
            }
        }
        .task(id: isAudioStarting) {
            isPreparingLong = false
            guard isAudioStarting else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard Task.isCancelled == false else { return }
            await MainActor.run {
                isPreparingLong = true
            }
        }
    }

    var content: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(messages, id: \.id) { message in
                    let isLastMessage = message.id == messages.last?.id
                    ChatMessageRowView(
                        message: message,
                        attachmentPreviewItems: messageAttachmentPreviewItemsByMessageID[message.id] ?? [],
                        isSpeaking: isSpeaking(message.id),
                        onToggleSpeech: { onSpeechToggle(message) },
                        onEdit: { onEdit(message) },
                        isEditEnabled: isEditEnabled,
                        isLast: isLastMessage,
                        isStreaming: isStreaming && message.role == .assistant && isLastMessage
                    )
                    .frame(maxWidth: maxWidth)
                    .opacity(message.id == editingMessageId ? 0.3 : 1)
                    .id(message.id)
                    .rowChrome(scrollbarWidth: scrollbarWidth)
                    #if os(iOS)
                        .padding(
                            .init(
                                top: 0,
                                leading: 16,
                                bottom: Self.messageBottomPadding(for: message.role, isLast: isLastMessage),
                                trailing: 8
                            )
                        )
                    #else
                        .padding(
                            .init(
                                top: message.id == messages.first?.id ? legacyMacOSListTopInset + 2 : 2,
                                leading: 0,
                                bottom: Self.messageBottomPadding(for: message.role, isLast: isLastMessage),
                                trailing: 0
                            )
                        )
                    #endif
                }

                VStack {
                    ChatConversationStatusIndicator(
                        conversationId: conversationId,
                        conversationAppErrorCode: conversationAppErrorCode,
                        presentedAppError: presentedAppError,
                        provider: provider,
                        conversationState: conversationState,
                        isAwaitingResponse: isAwaitingResponse,
                        historyPhase: historyPhase,
                        isSessionConnected: isSessionConnected,
                        canRetry: canRetry,
                        onRetry: onRetry,
                        errorMessage: errorMessage,
                        activeToolDisplayNames: activeToolDisplayNames
                    )
                    .id(statusIndicatorID)
                    .frame(maxWidth: maxWidth)
                }
                .rowChrome(scrollbarWidth: scrollbarWidth)
                #if os(iOS)
                    .padding(.init(top: 8, leading: 16, bottom: 0, trailing: 8))
                #else
                    .padding(
                        .init(
                            top: messages.isEmpty ? legacyMacOSListTopInset : 0,
                            leading: 0,
                            bottom: 8,
                            trailing: 0
                        )
                    )
                #endif
                .id(bottomID)
            }
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        #endif
        #if os(macOS)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { newWidth in
                if availableWidth != newWidth {
                    availableWidth = newWidth
                }
            }
        #endif
        .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
            let bottomGap = geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
            #if os(macOS)
                let resolvedContentWidth = geo.contentSize.width - geo.contentInsets.leading - geo.contentInsets.trailing
            #else
                let resolvedContentWidth: CGFloat = 0
            #endif
            return ScrollMetrics(
                isAtBottom: bottomGap <= 8,
                containerSize: geo.containerSize,
                contentInsets: geo.contentInsets,
                contentWidth: resolvedContentWidth
            )
        } action: { previous, metrics in
            #if os(macOS)
                if contentWidth != metrics.contentWidth {
                    contentWidth = metrics.contentWidth
                }
            #endif
            if shouldStickToBottom(previous: previous, current: metrics) {
                scrollToBottom(animated: false)
            }
        }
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
        .task(id: errorMessage) {
            guard let msg = errorMessage, msg.isEmpty == false else { return }
            scrollToBottom()
        }
        .task(id: isStreaming) {
            if isStreaming {
                wasStreaming = true
                scrollToBottom(animated: true)
            } else {
                guard wasStreaming else { return }
                scrollToLastMessage(anchor: .top) {
                    messages.last?.role == .assistant
                }
                wasStreaming = false
            }
        }
    }

    private var bottomID: String {
        let lastMessageId = messages.last?.id.uuidString ?? ""
        return "\(lastMessageId)-\(conversationState)-\(historyPhase)-\(activeToolDisplayNamesToken)"
    }

    private var statusIndicatorID: String {
        "\(conversationState)-\(historyPhase)-\(isAwaitingResponse)-\(isSessionConnected)-\(errorMessage ?? "")-\(activeToolDisplayNamesToken)"
    }

    private var activeToolDisplayNamesToken: String {
        activeToolDisplayNames.joined(separator: "|")
    }

    private var scrollbarWidth: CGFloat {
        #if os(macOS)
            guard contentWidth > 50, availableWidth > 50 else { return 0 }
            let raw = max(0, availableWidth - contentWidth)
            return raw < 50 ? raw : 0
        #else
            return 0
        #endif
    }

    private var maxWidth: CGFloat {
        let initial: CGFloat = AppStyles.mainContainerMaxWidth
        #if os(macOS)
            guard contentWidth > 50 else { return .infinity }
            let scrollbar = scrollbarWidth
            return min(initial, contentWidth) - (scrollbar > 0 ? scrollbar * 2 : 40)
        #else
            return initial
        #endif
    }

    private var isStreaming: Bool {
        isAwaitingResponse || conversationState == .streaming
    }

    static func messageBottomPadding(for role: MessageRole, isLast: Bool) -> CGFloat {
        #if os(iOS)
            let base: CGFloat = 16
        #else
            let base: CGFloat = 2
        #endif
        let extra: CGFloat = (role == .assistant && !isLast) ? 4 : 0
        return base + extra
    }

    private var legacyMacOSListTopInset: CGFloat {
        #if os(macOS)
            if #available(macOS 26, *) {
                return 0
            } else {
                return 12
            }
        #else
            return 0
        #endif
    }

    private func scrollToLastMessage(
        animated: Bool = true,
        anchor: UnitPoint = .bottom,
        _ shouldScroll: @escaping () -> Bool = { true }
    ) {
        Task { @MainActor in
            guard let lastMessage = messages.last,
                let p = proxy,
                shouldScroll()
            else { return }

            if animated {
                withAnimation(.easeInOut(duration: 0.3)) {
                    p.scrollTo(lastMessage.id, anchor: anchor)
                }
            } else {
                p.scrollTo(lastMessage.id, anchor: anchor)
            }
        }
    }

    private func scrollToBottom(
        animated: Bool = true,
        anchor: UnitPoint = .bottom,
        _ shouldScroll: @escaping () -> Bool = { true }
    ) {
        Task { @MainActor in
            guard let p = proxy, shouldScroll() else { return }

            if animated {
                withAnimation(.easeInOut(duration: 0.3)) {
                    p.scrollTo(bottomID, anchor: anchor)
                }
            } else {
                p.scrollTo(bottomID, anchor: anchor)
            }
        }
    }

    private func shouldStickToBottom(
        previous: ScrollMetrics,
        current: ScrollMetrics
    ) -> Bool {
        guard previous.isAtBottom else { return false }
        return previous.containerSize != current.containerSize
            || previous.contentInsets != current.contentInsets
    }

    private func statusOverlay(_ content: ChatBannerContent) -> some View {
        ChatBannerView(content: content)
            .textSelection(.enabled)
            .appConversationPaddingHorizontal()
            .frame(maxWidth: maxWidth)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
    }

    private var bannerContent: ChatBannerContent? {
        return ChatBannerContent.audioOnlyStatus(
            statusMessage: audioStatusMessage,
            errorMessage: audioErrorMessage,
            isStarting: isAudioStarting,
            isStopping: isAudioStopping,
            isPreparingLong: isPreparingLong,
            isRecording: isAudioRecording,
            isAssistantSpeaking: isAssistantSpeaking,
            onDismissError: onDismissAudioError
        )
    }
}

extension View {
    fileprivate func rowChrome(
        scrollbarWidth: CGFloat
    ) -> some View {
        self
            .padding(.leading, scrollbarWidth)
            .padding(.trailing, 0)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
    }
}
