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
    let availableWidth: CGFloat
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
    @State private var isPreparingLong: Bool = false
    @State private var expandedUserMessageIds: Set<UUID> = []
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
        .onChange(of: conversationId) {
            expandedUserMessageIds.removeAll()
        }
        .id(conversationId)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
            let bottomGap = geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
            let isAtBottom = bottomGap <= 8

            let contentWidth = geo.contentSize.width - geo.contentInsets.leading - geo.contentInsets.trailing
            #if os(macOS)
                let scrollbarWidth = max(0, availableWidth - contentWidth)
            #else
                let scrollbarWidth: CGFloat = 0
            #endif
            return ScrollMetrics(
                isAtBottom: isAtBottom,
                contentOffsetY: geo.contentOffset.y,
                contentWidth: contentWidth,
                contentHeight: geo.contentSize.height,
                contentInsets: geo.contentInsets,
                containerWidth: geo.containerSize.width,
                containerHeight: geo.containerSize.height,
                scrollbarWidth: scrollbarWidth
            )
        } action: { previous, metrics in
            latestMetrics = metrics
            scrollToBottom(animated: false) {
                shouldStickToBottom(previous: previous, current: metrics)
            }
        }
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
        List {
            ForEach(messages, id: \.id) { message in
                ChatMessageRowView(
                    message: message,
                    attachmentPreviewItems: messageAttachmentPreviewItemsByMessageID[message.id] ?? [],
                    isSpeaking: isSpeaking(message.id),
                    onToggleSpeech: { onSpeechToggle(message) },
                    onEdit: { onEdit(message) },
                    isEditEnabled: isEditEnabled,
                    isLast: message.id == messages.last?.id,
                    isUserMessageExpanded: expandedUserMessageIds.contains(message.id),
                    onToggleUserMessageExpansion: {
                        toggleUserMessageExpansion(message.id)
                    }
                )
                .frame(maxWidth: maxWidth)
                .opacity(message.id == editingMessageId ? 0.3 : 1)
                .id(message.id)
                .rowChrome(scrollbarWidth: latestMetrics.scrollbarWidth)
                #if os(iOS)
                    .listRowInsets(.init(top: 0, leading: 16, bottom: 16, trailing: 8))
                #else
                    .listRowInsets(
                        .init(
                            top: message.id == messages.first?.id ? legacyMacOSListTopInset + 2 : 2,
                            leading: 0,
                            bottom: 2,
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
            .rowChrome(scrollbarWidth: latestMetrics.scrollbarWidth)
            #if os(iOS)
                .listRowInsets(.init(top: 8, leading: 16, bottom: 0, trailing: 8))
            #else
                .listRowInsets(
                    .init(
                        top: messages.isEmpty ? legacyMacOSListTopInset : 0,
                        leading: 0,
                        bottom: 0,
                        trailing: 0
                    )
                )
            #endif
            .id(bottomID)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        #endif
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

    private var maxWidth: CGFloat {
        let initial: CGFloat = AppStyles.mainContainerMaxWidth
        #if os(macOS)
            let scrollbarWidth = latestMetrics.scrollbarWidth
            guard scrollbarWidth < 50, latestMetrics.contentWidth > 50 else { return .infinity }
            return min(initial, latestMetrics.contentWidth) - (scrollbarWidth > 0 ? scrollbarWidth * 2 : 40)
        #else
            return initial
        #endif
    }

    private var isStreaming: Bool {
        isAwaitingResponse || conversationState == .streaming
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

    private func toggleUserMessageExpansion(_ messageId: UUID) {
        if expandedUserMessageIds.contains(messageId) {
            expandedUserMessageIds.remove(messageId)
        } else {
            expandedUserMessageIds.insert(messageId)
        }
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

        let containerChanged =
            previous.containerHeight != current.containerHeight
            || previous.containerWidth != current.containerWidth
        let insetsChanged = previous.contentInsets != current.contentInsets
        return containerChanged || insetsChanged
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
            .listRowSeparator(.hidden)
            .padding(.leading, scrollbarWidth)
            .padding(.trailing, 0)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
    }
}
