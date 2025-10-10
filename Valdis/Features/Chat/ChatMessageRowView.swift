import MarkdownUI
import SwiftUI

struct ChatMessageRowView: View {
    let message: MessageSnapshot
    let containerWidth: CGFloat
    let onRetry: (() -> Void)?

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
        containerWidth: CGFloat,
        onRetry: (() -> Void)? = nil
    ) {
        self.message = message
        self.containerWidth = containerWidth
        self.onRetry = onRetry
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
            switch message.state {
            case .cancelled:
                Text("Response was cancelled")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            case .streaming:
                VStack(alignment: .leading, spacing: 8) {
                    if message.text.isEmpty == false {
                        assistantMarkdown(message.text)
                    }

                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)

                        Text("Generating response…")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            case .error:
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.octagon.fill")
                        Text(message.error?.message ?? "Assistant run failed")
                    }

                    if let details = message.error?.details, details.isEmpty == false {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(details.sorted(by: { $0.key < $1.key }), id: \.key) { pair in
                                Text("\(pair.key): \(pair.value)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.leading, 26)
                    }

                    if let onRetry {
                        Button("Retry", action: onRetry)
                            .font(.system(size: 13, weight: .semibold))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(.accentColor)
                            .padding(.top, 4)
                    }
                }
                .foregroundStyle(.red)
                .font(.system(size: 15))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            default:
                assistantMarkdown(message.text)
            }
        case .user:
            HStack {
                Spacer()

                Markdown(message.text)
                    .markdownTheme(.docC)
                    .markdownTextStyle { FontSize(15) }
                    .textSelection(.enabled)  // Включаем выделение текста
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .background(.gray.opacity(0.2))
                    .cornerRadius(16)
                    .frame(maxWidth: containerWidth * 2 / 3, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // Определяем, нужно ли показывать тулбар
    private var shouldShowToolbar: Bool {
        switch message.state {
        case .streaming, .cancelled:
            return false
        case .error:
            return !message.text.isEmpty
        default:
            return !message.text.isEmpty
        }
    }

    // Мини-тулбар с кнопками
    @ViewBuilder
    private var messageToolbar: some View {
        HStack(spacing: 12) {
            if message.role == .assistant {
                copyButton
                Spacer()
            } else {
                Spacer()
                copyButton
            }
        }
    }
}

extension ChatMessageRowView {
    @ViewBuilder
    fileprivate func assistantMarkdown(_ text: String) -> some View {
        Markdown(text)
            .markdownTheme(.docC)
            .markdownTextStyle {
                FontSize(15)
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}


fileprivate extension ChatMessageRowView {
    @ViewBuilder
    var copyButton: some View {
        Button(action: copyToClipboard) {
            Image(systemName: "list.clipboard")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(6)  // Увеличиваем область клика
        }
        .buttonStyle(.plain)
        .help("Copy to clipboard")
        .contentShape(Rectangle())
        .overlay {
            if showCopyToast {
                Image(systemName: "checkmark.circle.fill")
                    .transition(.scale.combined(with: .opacity))
                    .animation(.spring(response: 0.35, dampingFraction: 0.9), value: showCopyToast)
                    .allowsHitTesting(false)
            }
        }
    }

    func copyToClipboard() {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
        #elseif os(iOS)
            UIPasteboard.general.string = message.text
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
            withAnimation { showCopyToast = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                withAnimation { showCopyToast = false }
            }
        #endif
    }
}
