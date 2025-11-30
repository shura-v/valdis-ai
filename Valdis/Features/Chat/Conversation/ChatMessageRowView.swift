import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let isSpeaking: Bool
    let availableWidth: CGFloat
    let onToggleSpeech: (() -> Void)?

    @State private var showToolbar: Bool = {
        #if os(iOS)
            return true
        #else
            return false
        #endif
    }()
    @State private var showCopyToast = false

    init(
        message: MessageSnapshot,
        isSpeaking: Bool,
        availableWidth: CGFloat,
        onToggleSpeech: (() -> Void)? = nil
    ) {
        self.message = message
        self.isSpeaking = isSpeaking
        self.availableWidth = availableWidth
        self.onToggleSpeech = onToggleSpeech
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
    }

    @ViewBuilder
    private var messageContent: some View {
        switch message.role {
        case .assistant:
            markdown(message.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .user:
            HStack {
                Spacer()

                markdown(message.text)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(.gray.opacity(0.2))
                    .cornerRadius(12)
                    .frame(maxWidth: min(960.0, availableWidth) * 2 / 3, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
            }
        }
    }
}

extension ChatMessageRowView {
    fileprivate func markdown(_ text: String) -> some View {
        Markdown(message.text)
            .markdownTheme(.docC)
            .markdownTextStyle { FontSize(AppFonts.conversation) }

            //            .markdownBlockStyle(\.blockquote) { configuration in
            //                configuration.label
            //                    .padding()
            //                    .markdownTextStyle {
            //                        FontCapsVariant(.lowercaseSmallCaps)
            //                        FontWeight(.semibold)
            //                        BackgroundColor(nil)
            //                    }
            //                    .overlay(alignment: .leading) {
            //                        Rectangle()
            //                            .fill(Color.teal)
            //                            .frame(width: 4)
            //                    }
            //                    .background(Color.teal.opacity(0.5))
            //            }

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
        toolbarButton(
            systemName: "list.clipboard",
            help: "Copy to clipboard",
            action: copyToClipboard
        )
        .overlay {
            if showCopyToast {
                Image(systemName: "checkmark.circle.fill")
                    .transition(.scale.combined(with: .opacity))
                    .animation(.spring(response: 0.35, dampingFraction: 0.9), value: showCopyToast)
                    .allowsHitTesting(false)
            }
        }
    }

    fileprivate func copyToClipboard() {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
        #elseif os(iOS)
            UIPasteboard.general.string = message.text
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
            withAnimation { showCopyToast = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                withAnimation { showCopyToast = false }
            }
        #endif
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
