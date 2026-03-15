import SwiftUI

struct ChatBannerContent {
    let message: String
    let style: ChatBannerView.Style
    let isError: Bool
    let onDismiss: (() -> Void)?
}

struct ChatBannerView: View {
    struct Style {
        let iconName: String?
        let foreground: Color
        let background: AnyShapeStyle
        
        static let error = Style(
            iconName: "xmark.octagon.fill",
            foreground: .red,
            background: AnyShapeStyle(.thinMaterial)
        )
        
        static func transcript(color: Color = .primary) -> Style {
            .init(
                iconName: nil,
                foreground: color,
                background: AnyShapeStyle(.thinMaterial)
            )
        }
        
        static func status(color: Color = .primary) -> Style {
            transcript(color: color)
        }
    }
    
    let message: String
    let isError: Bool
    let onDismiss: (() -> Void)?
    var style: Style = .error
    @State private var isDismissed = false

    init(message: String, style: Style = .error, isError: Bool = false, onDismiss: (() -> Void)? = nil) {
        self.message = message
        self.style = style
        self.isError = isError
        self.onDismiss = onDismiss
    }

    init(content: ChatBannerContent) {
        self.message = content.message
        self.style = content.style
        self.isError = content.isError
        self.onDismiss = content.onDismiss
    }
    
    var body: some View {
        Group {
            if isDismissed == false {
                content
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isDismissed)
        .onChange(of: message) { _, _ in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                isDismissed = false
            }
        }
    }

    var content: some View {
        HStack(spacing: 8) {
            if let iconName = style.iconName {
                Image(systemName: iconName)
            }
            Text(message)
                .multilineTextAlignment(.center)
            if isError, onDismiss != nil {
                Button(action: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        isDismissed = true
                    }
                    onDismiss?()
                }) {
                    Image(systemName: "xmark")
                        .accessibilityHidden(true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error")
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .font(.system(size: 14))
        .foregroundStyle(style.foreground)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(style.background)
        )
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

extension ChatBannerContent {
    static func statusBannerContent(
        statusMessage: String?,
        errorMessage: String?,
        isStarting: Bool,
        isStopping: Bool,
        isPreparingLong: Bool,
        isRecording: Bool,
        isAssistantSpeaking: Bool,
        conversationState: ConversationState?,
        conversationErrorMessage: String? = nil,
        conversationAppErrorCode: AppErrorCode? = nil,
        onDismissError: (() -> Void)?
    ) -> ChatBannerContent? {
        switch conversationState {
        case .streaming, .error:
            return conversationStateStatus(
                conversationState,
                conversationErrorMessage,
                conversationAppErrorCode
            )
        default:
            break
        }
        
        if let error = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            return .init(
                message: error,
                style: .status(color: .red),
                isError: true,
                onDismiss: onDismissError
            )
        }

        if let status = statusMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            return .init(
                message: status,
                style: .status(color: .red),
                isError: false,
                onDismiss: nil
            )
        }

        if isStopping {
            return .init(
                message: "Stopping…",
                style: .status(color: .secondary),
                isError: false,
                onDismiss: nil
            )
        }

        if isStarting {
            return .init(
                message: isPreparingLong
                    ? "Starting… this may take a while.\nWaking up the llama 🦙🎧"
                    : "Starting…",
                style: .status(color: .secondary),
                isError: false,
                onDismiss: nil
            )
        }

        if isRecording && !isAssistantSpeaking {
            return .init(
                message: "Listening…",
                style: .status(color: .primary),
                isError: false,
                onDismiss: nil
            )
        }

        return nil
    }

    private static var conversationStateStatus: (ConversationState?, String?, AppErrorCode?) -> ChatBannerContent? {
        { conversationState, conversationErrorMessage, conversationAppErrorCode in
            guard let conversationState else { return nil }
            switch conversationState {
            case .idle:
                return nil
            case .streaming:
                return .init(
                    message: "Valdis is thinking…",
                    style: .status(color: .primary),
                    isError: false,
                    onDismiss: nil
                )
            case .error:
                let trimmedConversationErrorMessage =
                    conversationErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                let text: String
                if let conversationAppErrorCode, conversationAppErrorCode != .unknown {
                    text = conversationAppErrorCode.summary
                } else {
                    text = trimmedConversationErrorMessage
                        ?? conversationAppErrorCode?.summary
                        ?? "Something went wrong."
                }
                return .init(
                    message: text,
                    style: .status(color: .red),
                    isError: true,
                    onDismiss: nil
                )
            }
        }
    }

    static func audioOnlyStatus(
        statusMessage: String?,
        errorMessage: String?,
        isStarting: Bool,
        isStopping: Bool,
        isPreparingLong: Bool,
        isRecording: Bool,
        isAssistantSpeaking: Bool,
        onDismissError: (() -> Void)?
    ) -> ChatBannerContent? {
        statusBannerContent(
            statusMessage: statusMessage,
            errorMessage: errorMessage,
            isStarting: isStarting,
            isStopping: isStopping,
            isPreparingLong: isPreparingLong,
            isRecording: isRecording,
            isAssistantSpeaking: isAssistantSpeaking,
            conversationState: nil,
            conversationErrorMessage: nil,
            conversationAppErrorCode: nil,
            onDismissError: onDismissError
        )
    }

    static func fullStatus(
        statusMessage: String?,
        errorMessage: String?,
        isStarting: Bool,
        isStopping: Bool,
        isPreparingLong: Bool,
        isRecording: Bool,
        isAssistantSpeaking: Bool,
        conversationState: ConversationState?,
        conversationErrorMessage: String? = nil,
        conversationAppErrorCode: AppErrorCode? = nil,
        onDismissError: (() -> Void)?
    ) -> ChatBannerContent? {
        statusBannerContent(
            statusMessage: statusMessage,
            errorMessage: errorMessage,
            isStarting: isStarting,
            isStopping: isStopping,
            isPreparingLong: isPreparingLong,
            isRecording: isRecording,
            isAssistantSpeaking: isAssistantSpeaking,
            conversationState: conversationState,
            conversationErrorMessage: conversationErrorMessage,
            conversationAppErrorCode: conversationAppErrorCode,
            onDismissError: onDismissError
        )
    }
}
