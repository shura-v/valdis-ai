import SwiftUI

struct ChatAudioInteractionView: View {
    @Environment(\.colorScheme) private var colorScheme

    var avatarGender: AvatarGender?
    var avatarControl: AvatarControl
    var isRecording: Bool
    var isPreparing: Bool
    var errorMessage: String?
    var conversationState: ConversationState
    var isAssistantSpeaking: Bool
    var speakAmplitude: Double
    var onToggleRecording: () -> Void
    var onStopInference: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        ZStack {
            backgroundLayer
            avatarLayer

            VStack(spacing: 16) {
                Spacer()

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
                    isStopEnabled: isStopEnabled,
                    onToggleRecording: onToggleRecording,
                    onStopInference: onStopInference,
                    onCancelTap: onCancelTap
                )
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .toolbarBackgroundVisibility(.hidden)
    }

    @ViewBuilder
    private var backgroundLayer: some View {
#if os(iOS)
        WavyBackground(
            backgroundShadeIntensity: 0.1,
            waveSpeedMultiplier: 0.25
        )
        .opacity(0.2)
        .ignoresSafeArea(edges: .bottom)
#else
        WavyBackground(
            backgroundShadeIntensity: 0.1,
            waveSpeedMultiplier: 0.25
        )
        .opacity(0.2)
#endif
    }

    @ViewBuilder
    private var avatarLayer: some View {
#if os(iOS)
        AvatarView(
            gender: avatarGender,
            speakLevel: clampedSpeakLevel,
            control: avatarControl,
            lightIntensityMultiplier: colorScheme == .dark ? 2.5 : 4
        )
        .ignoresSafeArea(edges: .bottom)
#else
        AvatarView(
            gender: avatarGender,
            speakLevel: clampedSpeakLevel,
            control: avatarControl,
            lightIntensityMultiplier: colorScheme == .dark ? 2.5 : 4
        )
#endif
    }

    private var trimmedError: String? {
        errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    private var clampedSpeakLevel: Float {
        let level = speakAmplitude
        return Float(min(1, max(0, level)))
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
            return nil
        case .streaming:
            return ("Valdis is thinking…", .status(color: .primary))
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
            return (text, .status(color: .red))
        }
    }

    private var isStopEnabled: Bool {
        if isAssistantSpeaking {
            return true
        }
        return conversationState == .streaming
    }
}

private struct ChatAudioInteractionControls: View {
    var isRecording: Bool
    var isBusy: Bool
    var isStopEnabled: Bool
    var onToggleRecording: () -> Void
    var onStopInference: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        VStack {
            HStack(spacing: 12) {
              micButton
              stopButton
              closeButton
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background {
                Color.clear
                .glassEffect(.regular)
                .opacity(0.5)
            }
        }
        .padding(.bottom, 16)
    }

    var micButton: some View {
        Button(action: onToggleRecording) {
            Image(systemName: isRecording ? "microphone.slash.fill" : "microphone.fill")
                .accessibilityHidden(true)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: isBusy ? .gray.opacity(0.6) : (isRecording ? .red : .blue),
                size: 48,
                fontSize: 20
            )
        )
        .disabled(isBusy)
        .accessibilityLabel(isRecording ? "Stop voice input" : "Start voice input")
    }

    var stopButton: some View {
        Button(action: onStopInference) {
            Image(systemName: "stop.fill")
                .accessibilityHidden(true)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: isStopEnabled ? .orange : .gray.opacity(0.6),
                iconColor: isStopEnabled ? .white : .white.opacity(0.2),
                size: 48,
                fontSize: 16
            )
        )
        .disabled(!isStopEnabled)
        .accessibilityLabel("Stop response")
    }

    var closeButton: some View {
        Button(action: onCancelTap) {
            Image(systemName: "xmark")
                .accessibilityHidden(true)
        }
        .buttonStyle(CircleButtonStyle(color: .gray.opacity(0.6), size: 48, fontSize: 16))
        .accessibilityLabel("Cancel")
    }
}
