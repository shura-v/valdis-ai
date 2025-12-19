import SwiftUI

struct ChatAudioInteractionView: View {
    var isRecording: Bool
    var isPreparing: Bool
    var errorMessage: String?
    var conversationState: ConversationState
    var isAssistantSpeaking: Bool
    var onToggleRecording: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            AvatarView(avatarName: "f asian nice dress animated")
            
            Spacer(minLength: 0)

            if let status = statusContent {
                HStack {
                    Spacer()
                    ChatBannerView(message: status.message, style: status.style)
                    Spacer()
                }
            }

            ChatAudioInteractionControls(
                isRecording: isRecording,
                isBusy: isPreparing,
                onToggleRecording: onToggleRecording,
                onCancelTap: onCancelTap
            )
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.vertical, 24)
        .padding(.horizontal, 24)
    }

    private var trimmedError: String? {
        errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    private var statusContent: (message: String, style: ChatBannerView.Style)? {
        if let error = trimmedError {
            return (error, .status(color: .red))
        }

        if isPreparing {
            return ("Initializing…", .status(color: .secondary))
        }

        if isAssistantSpeaking {
            return nil
        }

        switch conversationState {
        case .idle:
            return ("Waiting for speech…", .status(color: .secondary))
        case .streaming:
            return ("Valdis is thinking…", .status(color: .primary))
        case .error(let message):
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Something went wrong."
            return (text, .status(color: .red))
        }
    }
}

private struct ChatAudioInteractionControls: View {
    var isRecording: Bool
    var isBusy: Bool
    var onToggleRecording: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            micButton
            closeButton
        }
    }

    var micButton: some View {
        Button(action: onToggleRecording) {
            Image(systemName: isRecording ? "microphone.slash.fill" : "microphone.fill")
                    .accessibilityHidden(true)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: isBusy ? .gray.opacity(0.5) : (isRecording ? .red : .blue),
                size: 48,
                fontSize: 20
            )
        )
        .disabled(isBusy)
        .accessibilityLabel(isRecording ? "Stop voice input" : "Start voice input")
    }

    var closeButton: some View {
        Button(action: onCancelTap) {
            Image(systemName: "xmark")
                .accessibilityHidden(true)
        }
        .buttonStyle(CircleButtonStyle(color: .gray.opacity(0.4), size: 48, fontSize: 16))
        .accessibilityLabel("Cancel")
    }
}
