import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let attachmentPreviewItems: [AttachmentPreviewItem]
    let isSpeaking: Bool
    let onToggleSpeech: (() -> Void)?
    let onEdit: (() -> Void)?
    let isEditEnabled: Bool
    let isLast: Bool
    let isUserMessageExpanded: Bool
    let onToggleUserMessageExpansion: () -> Void

    private let collapsedUserMessageCharacterLimit = 1024
    private let collapsedUserMessageLineLimit = 20
    private let userHeightToggleReservedHeight: CGFloat = 34

    @State private var isHovering = false

    @Environment(\.colorScheme) private var colorScheme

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
    }

    private var showsToolbar: Bool {
        #if os(iOS)
            return true
        #else
            return isLast || isSpeaking || isHovering
        #endif
    }

    // Определяем, нужно ли показывать тулбар
    var shouldShowToolbar: Bool {
        #if os(iOS)
            if message.role == .user {
                return false
            }
        #endif
        return message.text.isEmpty == false
            || (message.role == .user && attachmentPreviewItems.isEmpty == false)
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
                if message.text.isEmpty == false {
                    copyButton
                }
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
                    #if os(iOS)
                        .contextMenu {
                            if isEditEnabled, let onEdit {
                                Button {
                                    onEdit()
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                            }
                        }
                    #endif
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

        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                userMessageMarkdown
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

                if shouldOfferUserHeightToggle {
                    Spacer(minLength: userHeightToggleReservedHeight)
                }
            }
            if shouldOfferUserHeightToggle {
                userHeightToggleButton
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(userMessageBackgroundColor)
        .cornerRadius(16)
        .frame(maxWidth: maxWidth, alignment: .trailing)
    }

    @ViewBuilder
    private var userMessageMarkdown: some View {
        MarkdownText(displayedUserMessageText)
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
    }

    private var shouldOfferUserHeightToggle: Bool {
        message.text.count > collapsedUserMessageCharacterLimit
            || message.text.split(separator: "\n", omittingEmptySubsequences: false).count > collapsedUserMessageLineLimit
    }

    private var displayedUserMessageText: String {
        guard shouldOfferUserHeightToggle else { return message.text }
        guard isUserHeightLimited else { return message.text }

        let characterLimitedText = String(message.text.prefix(collapsedUserMessageCharacterLimit))
        let lines = characterLimitedText.split(separator: "\n", omittingEmptySubsequences: false)
        let lineLimitedText = lines
            .prefix(collapsedUserMessageLineLimit)
            .joined(separator: "\n")
        return "\(lineLimitedText)…"
    }

    private var userHeightToggleButton: some View {
        Button(action: onToggleUserMessageExpansion) {
            HStack {
                Spacer()
                Image(systemName: isUserHeightLimited ? "chevron.down" : "chevron.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                Spacer()
            }
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)
    }

    private var isUserHeightLimited: Bool {
        shouldOfferUserHeightToggle && !isUserMessageExpanded
    }

    private var userMessageBackgroundColor: Color {
        Color.accentColor.opacity(colorScheme == .dark ? 0.3 : 0.125)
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
