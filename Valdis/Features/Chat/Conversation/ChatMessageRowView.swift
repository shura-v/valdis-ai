import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let attachmentPreviewItems: [AttachmentPreviewItem]
    let isSpeaking: Bool
    let onToggleSpeech: (() -> Void)?
    let onEdit: (() -> Void)?
    let isEditEnabled: Bool
    let isLast: Bool

    private let userMessageMaxHeight: CGFloat = 400

    @State private var isHovering = false

    @Environment(\.colorScheme) private var colorScheme

    @State private var isUserHeightLimited = false
    @State private var shouldShowUserHeightToggle = false
    @State private var hasEvaluatedUserHeight = false

    var body: some View {
        let isAssistant = message.role == .assistant
        #if os(iOS)
            let spacing: CGFloat = 12
        #else
            let spacing: CGFloat = isAssistant ? 6 : 4
        #endif
        VStack(alignment: isAssistant ? .leading : .trailing, spacing: spacing) {
            messageContent

            if shouldShowToolbar {
                messageToolbar
                    .opacity(showsToolbar ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: showsToolbar)
            }
        }
        #if os(macOS)
            .onHover { isHovering in
                self.isHovering = isHovering
            }
        #endif
        .onChange(of: message.text) { _, _ in
            resetUserHeightStateForUserMessage()
        }
    }

    private var showsToolbar: Bool {
        #if os(iOS)
            return true
        #else
            return isLast || isSpeaking || isHovering
        #endif
    }

    // Определяем, нужно ли показывать тулбар
    private var shouldShowToolbar: Bool {
        #if os(iOS)
            if message.role == .user {
                return false
            }
        #endif
        return !message.text.isEmpty
    }

    // Мини-тулбар с кнопками
    @ViewBuilder
    private var messageToolbar: some View {
        HStack(spacing: 4) {
            if message.role == .assistant {
                copyButton
                speechButton
                Spacer()
            } else {
                Spacer()
                copyButton
                editButton
            }
        }
    }

    @ViewBuilder
    private var messageContent: some View {
        switch message.role {
        case .assistant:
            if attachmentPreviewItems.isEmpty == false {
                AttachmentStripView(
                    items: attachmentPreviewItems,
                    layout: .wrapped
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, message.text.isEmpty == false ? 4 : 0)
            }

            if message.text.isEmpty == false {
                MarkdownText(message.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .user:
            if attachmentPreviewItems.isEmpty == false {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)

                    AttachmentStripView(
                        items: attachmentPreviewItems,
                        layout: .wrapped
                    )
                    .frame(alignment: .trailing)
                }
                .padding(.bottom, message.text.isEmpty == false ? 4 : 0)
            }

            if message.text.isEmpty == false {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)

                    userMessageText
                }
            }
        }
    }

    @ViewBuilder
    private var userMessageText: some View {
        let maxWidth = AppStyles.mainContainerMaxWidth * 2 / 3

        VStack {
            MarkdownText(message.text)
                .padding(.vertical, 10)
                .padding(.horizontal, 16)
                .background(heightCalculator)
                .modifier(
                    UserHeightLimitModifier(isLimited: isUserHeightLimited, maxHeight: userMessageMaxHeight)
                )
                .onPreferenceChange(UserMessageSizePreferenceKey.self) { size in
                    guard !hasEvaluatedUserHeight else { return }
                    guard size.width.isFinite, size.height.isFinite, size.width >= 80 else { return }
                    hasEvaluatedUserHeight = true
                    let exceedsLimit = size.height > userMessageMaxHeight
                    isUserHeightLimited = exceedsLimit
                    shouldShowUserHeightToggle = exceedsLimit
                }
                #if os(iOS)
                    .contextMenu {
                        Button {
                            copyUserMessage()
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }

                        if isEditEnabled, let onEdit {
                            Button {
                                onEdit()
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                        }
                    }
                #endif
            if shouldShowUserHeightToggle {
                userHeightToggleButton
                    .frame(maxWidth: .infinity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.accentColor.opacity(colorScheme == .dark ? 0.3 : 0.125))
        .cornerRadius(16)
        .frame(maxWidth: maxWidth, alignment: .trailing)
    }

    // MARK: - User Height Limit Modifier and Toggle Button
    private struct UserMessageSizePreferenceKey: PreferenceKey {
        static var defaultValue: CGSize { .zero }

        static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
            let next = nextValue()
            value.width = max(value.width, next.width)
            value.height = max(value.height, next.height)
        }
    }
    
    private var heightCalculator: some View {
        GeometryReader { proxy in
            Color.clear
                .preference(key: UserMessageSizePreferenceKey.self, value: proxy.size)
        }
    }

    private struct UserHeightLimitModifier: ViewModifier {
        let isLimited: Bool
        let maxHeight: CGFloat

        func body(content: Content) -> some View {
            if isLimited {
                content
                    .frame(maxHeight: maxHeight, alignment: .top)
                    .clipped()
            } else {
                content
            }
        }
    }

    private var userHeightToggleButton: some View {
        Button(action: { isUserHeightLimited.toggle() }) {
            HStack {
                Spacer()
                Image(systemName: isUserHeightLimited ? "arrow.down" : "arrow.up")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)
    }

    private func resetUserHeightStateForUserMessage() {
        guard message.role == .user else { return }
        hasEvaluatedUserHeight = false
        isUserHeightLimited = false
        shouldShowUserHeightToggle = false
    }
}

#if os(iOS)
    extension ChatMessageRowView {
        fileprivate func copyUserMessage() {
            UIPasteboard.general.string = message.text
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
    }
#endif

extension ChatMessageRowView {
    @ViewBuilder
    fileprivate var speechButton: some View {
        if let onToggleSpeech {
            let button = toolbarButton(
                systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill",
                help: isSpeaking ? "Stop playback" : "Play with TTS",
                action: onToggleSpeech
            )

            if isSpeaking {
                button.tint(.red)
            } else {
                button
            }
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    fileprivate var copyButton: some View {
        CopyToClipboardButton(
            text: message.text,
            help: "Copy to clipboard",
        )
    }

    @ViewBuilder
    fileprivate var editButton: some View {
        if isEditEnabled, let onEdit, message.role == .user {
            toolbarButton(
                systemName: "pencil",
                help: "Edit message",
                action: onEdit
            )
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    fileprivate func toolbarButton(
        systemName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .smallButtonImage()
        }
        .smallButton()
        .buttonStyle(.bordered)
        .help(help)
    }
}
