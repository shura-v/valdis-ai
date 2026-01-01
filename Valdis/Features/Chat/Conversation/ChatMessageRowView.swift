import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let isSpeaking: Bool
    let availableWidth: CGFloat
    let onToggleSpeech: (() -> Void)?
    let onEdit: (() -> Void)?
    private let userMessageMaxHeight: CGFloat = 400

    @Environment(\.colorScheme) private var colorScheme

    @State private var showToolbar: Bool = {
        #if os(iOS)
            return true
        #else
            return false
        #endif
    }()
    @State private var isUserHeightLimited = false
    @State private var shouldShowUserHeightToggle = false
    @State private var hasEvaluatedUserHeight = false

    init(
        message: MessageSnapshot,
        isSpeaking: Bool,
        availableWidth: CGFloat,
        onToggleSpeech: (() -> Void)? = nil,
        onEdit: (() -> Void)? = nil
    ) {
        self.message = message
        self.isSpeaking = isSpeaking
        self.availableWidth = availableWidth
        self.onToggleSpeech = onToggleSpeech
        self.onEdit = onEdit
    }

    var body: some View {
        let isAssistant = message.role == .assistant
        VStack(alignment: isAssistant ? .leading : .trailing, spacing: isAssistant ? 4 : 0) {
            messageContent

            if shouldShowToolbar {
                messageToolbar
                    .opacity(showToolbar ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: showToolbar)
            }
        }
        .background(
            // Невидимый фон для расширения области взаимодействия
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
        )
        #if os(macOS)
            .onHover { isHovering in
                showToolbar = isHovering
            }
        #else
            .onAppear { showToolbar = true }
        #endif
        .onChange(of: message.text) { _, _ in
            resetUserHeightStateForUserMessage()
        }
    }

    @ViewBuilder
    private var messageContent: some View {
        switch message.role {
        case .assistant:
            markdown(message.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .user:
            let maxWidth = min(960.0, availableWidth) * 2 / 3

            HStack {
                Spacer()

                VStack {
                    markdown(message.text)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 16)
                        .background(
                            GeometryReader { proxy in
                                Color.clear
                                    .preference(key: UserMessageSizePreferenceKey.self, value: proxy.size)
                            }
                        )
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

                    if shouldShowUserHeightToggle {
                        userHeightToggleButton
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(0)
                .fixedSize(horizontal: false, vertical: true)
                .background(.gray.opacity(0.2))
                .cornerRadius(16)
                .frame(maxWidth: maxWidth, alignment: .trailing)
            }
        }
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

    // Определяем, нужно ли показывать тулбар
    private var shouldShowToolbar: Bool {
        return !message.text.isEmpty
    }

    // Мини-тулбар с кнопками
    @ViewBuilder
    private var messageToolbar: some View {
        HStack {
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

    private func resetUserHeightStateForUserMessage() {
        guard message.role == .user else { return }
        hasEvaluatedUserHeight = false
        isUserHeightLimited = false
        shouldShowUserHeightToggle = false
    }
}

extension ChatMessageRowView {
    private static var codeFont =
        Font
        .system(size: AppFonts.code)
        .monospaced()

    fileprivate func markdown(_ text: String) -> some View {
        Markdown(text)
            .markdownTextStyle { FontSize(AppFonts.conversation) }
            .markdownBlockStyle(\.codeBlock) { (configuration: CodeBlockConfiguration) in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        if let language = configuration.language, !language.isEmpty {
                            Text(language)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        CopyToClipboardButton(
                            text: configuration.content,
                            systemImage: "doc.on.doc",
                            help: "Copy code",
                            font: .system(size: 12, weight: .semibold),
                            frame: CGSize(width: 16, height: 16)
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 16)
                    .background(
                        colorScheme == .light
                            ? Color.black.opacity(0.06)
                            : Color.black.opacity(0.12)
                    )

                    Text(configuration.content)
                        .font(Self.codeFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 16)
                }
                .background(
                    colorScheme == .light
                        ? Color.black.opacity(0.05)
                        : Color.white.opacity(0.05)
                )
                .clipShape(.rect(cornerRadius: 16))
                .padding(.top, 12)
            }
            .markdownTheme(.docC)
            .textSelection(.enabled)
    }
}

extension ChatMessageRowView {
    @ViewBuilder
    fileprivate var speechButton: some View {
        if let onToggleSpeech {
            toolbarButton(
                systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill",
                help: isSpeaking ? "Stop playback" : "Play with TTS",
                action: onToggleSpeech
            )
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    fileprivate var copyButton: some View {
        CopyToClipboardButton(
            text: message.text,
            systemImage: "list.clipboard",
            help: "Copy to clipboard",
            font: .system(size: 12),
            frame: CGSize(width: 20, height: 20)
        )
    }

    @ViewBuilder
    fileprivate var editButton: some View {
        if let onEdit, message.role == .user {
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
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .help(help)
    }
}
