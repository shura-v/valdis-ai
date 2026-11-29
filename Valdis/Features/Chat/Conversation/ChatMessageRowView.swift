import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let attachmentPreviewItems: [AttachmentPreviewItem]
    let isSpeaking: Bool
    let onToggleSpeech: (() -> Void)?
    let onEdit: (() -> Void)?
    let isEditEnabled: Bool
    let isLast: Bool
    var isStreaming: Bool = false

    static let userMessageMaxHeight: CGFloat = 200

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
                guard message.role == .user else { return }
                self.isHovering = isHovering
            }
        #endif
    }

    var showsToolbar: Bool {
        #if os(iOS)
            return true
        #else
            return message.role == .assistant || isLast || isSpeaking || isHovering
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
                MarkdownText(message.text, isStreaming: isStreaming)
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

        userMessageMarkdownContainer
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
            .background(userMessageBackgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: maxWidth, alignment: .trailing)
    }

    @ViewBuilder
    private var userMessageMarkdownContainer: some View {
        MaxHeightProposalLayout(maxHeight: Self.userMessageMaxHeight) {
            ViewThatFits(in: .vertical) {
                userMessageMarkdown
                    .fixedSize(horizontal: false, vertical: true)

                ScrollView(.vertical) {
                    userMessageMarkdown
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(height: Self.userMessageMaxHeight)
            }
        }
    }

    @ViewBuilder
    private var userMessageMarkdown: some View {
        MarkdownText(message.text, hugsContentWidth: true)
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
    }

    private var userMessageBackgroundColor: Color {
        Color.accentColor.opacity(colorScheme == .dark ? 0.3 : 0.125)
    }
}

private struct MaxHeightProposalLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let constrainedProposal = ProposedViewSize(
            width: proposal.width,
            height: proposal.height.map { min($0, maxHeight) } ?? maxHeight
        )
        return subview.sizeThatFits(constrainedProposal)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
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
        .buttonBorderShape(.circle)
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
        .buttonBorderShape(.circle)
        .help(help)
    }
}
