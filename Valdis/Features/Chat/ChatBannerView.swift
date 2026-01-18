import SwiftUI

struct ChatBannerContent {
    let message: String
    let style: ChatBannerView.Style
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
    var style: Style = .error

    init(message: String, style: Style = .error) {
        self.message = message
        self.style = style
    }

    init(content: ChatBannerContent) {
        self.message = content.message
        self.style = content.style
    }

    var body: some View {
        HStack(spacing: 8) {
            if let iconName = style.iconName {
                Image(systemName: iconName)
            }
            Text(message)
                .multilineTextAlignment(.center)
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
        isPreparing: Bool,
        isPreparingLong: Bool,
        isRecording: Bool,
        isAssistantSpeaking: Bool,
        conversationState: ConversationState?
    ) -> ChatBannerContent? {
        if let error = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            return .init(
                message: error,
                style: .status(color: .red)
            )
        }

        if let status = statusMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            return .init(
                message: status,
                style: .status(color: .red)
            )
        }

        if isPreparing {
            return .init(
                message: isPreparingLong
                    ? "Initializing… this may take a while.\nWaking up the llama 🦙🎧"
                    : "Initializing…",
                style: .status(color: .secondary)
            )
        }

        if isRecording && !isAssistantSpeaking {
            return .init(
                message: "Listening…",
                style: .status(color: .primary)
            )
        }

        if isAssistantSpeaking {
            return nil
        }

        guard let conversationState else { return nil }

        switch conversationState {
        case .idle:
            return nil
        case .streaming:
            return .init(
                message: "Valdis is thinking…",
                style: .status(color: .primary)
            )
        case .error(let error):
            let text: String = {
                switch error {
                case .unfinishedResponse:
                    return "Unfinished response"
                case .cancelled:
                    return "Response was cancelled"
                case .unsupportedLanguage:
                    return "Unsupported language."
                case .capabilityUnavailable:
                    return "Capability unavailable."
                case .guardrailViolation:
                    return "Response blocked by guardrails."
                case .rateLimited:
                    return "Too many requests. Try again."
                case .concurrentRequests:
                    return "Another request is in progress."
                case .assetsUnavailable:
                    return "Required assets are unavailable."
                case .decodingFailure:
                    return "Failed to decode response."
                case .refusal:
                    return "The model refused to answer."
                case .unsupportedGuide:
                    return "Unsupported guide."
                case .failed:
                    return "Something went wrong."
                }
            }()
            return .init(
                message: text,
                style: .status(color: .red)
            )
        }
    }

    static func audioOnlyStatus(
        statusMessage: String?,
        errorMessage: String?,
        isPreparing: Bool,
        isPreparingLong: Bool,
        isRecording: Bool,
        isAssistantSpeaking: Bool
    ) -> ChatBannerContent? {
        statusBannerContent(
            statusMessage: statusMessage,
            errorMessage: errorMessage,
            isPreparing: isPreparing,
            isPreparingLong: isPreparingLong,
            isRecording: isRecording,
            isAssistantSpeaking: isAssistantSpeaking,
            conversationState: nil
        )
    }

    static func fullStatus(
        statusMessage: String?,
        errorMessage: String?,
        isPreparing: Bool,
        isPreparingLong: Bool,
        isRecording: Bool,
        isAssistantSpeaking: Bool,
        conversationState: ConversationState?
    ) -> ChatBannerContent? {
        statusBannerContent(
            statusMessage: statusMessage,
            errorMessage: errorMessage,
            isPreparing: isPreparing,
            isPreparingLong: isPreparingLong,
            isRecording: isRecording,
            isAssistantSpeaking: isAssistantSpeaking,
            conversationState: conversationState
        )
    }
}
