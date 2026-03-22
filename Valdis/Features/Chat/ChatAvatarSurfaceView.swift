import SwiftUI

struct ChatAvatarSurfaceView: View {
    @Environment(\.colorScheme) private var colorScheme

    var avatarGender: AvatarGender?
    var avatarControl: AvatarControl
    var isRecording: Bool
    var isPreparing: Bool
    var isStarting: Bool
    var isStopping: Bool
    var errorMessage: String?
    var statusMessage: String?
    var conversationState: ConversationState
    var conversationErrorMessage: String?
    var conversationAppErrorCode: AppErrorCode?
    var isAssistantSpeaking: Bool
    var isPlaybackPaused: Bool
    var isPauseSupported: Bool
    var speakAmplitude: Double
    var onToggleRecording: () -> Void
    var onStopInference: () -> Void
    var onToggleMute: () -> Void
    var onCancelTap: () -> Void
    var onDismissError: (() -> Void)?

    @State private var isPreparingLong: Bool = false

    var body: some View {
        ZStack {
            backgroundLayer
                .ignoresSafeArea(edges: .all)
            avatarLayer

            VStack(spacing: 16) {
                Spacer()

                if let status = bannerContent {
                    HStack {
                        Spacer()
                        ChatBannerView(content: status)
                        Spacer()
                    }
                }

                ChatAvatarControls(
                    isRecording: isRecording,
                    isBusy: isPreparing,
                    isStarting: isStarting,
                    isStopping: isStopping,
                    isInferenceRunning: conversationState == .streaming,
                    isAssistantSpeaking: isAssistantSpeaking,
                    isPlaybackPaused: isPlaybackPaused,
                    isPauseSupported: isPauseSupported,
                    onToggleRecording: onToggleRecording,
                    onStopInference: onStopInference,
                    onToggleMute: onToggleMute,
                    onCancelTap: onCancelTap
                )
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .ignoresSafeArea(edges: .vertical)
        .toolbarBackgroundVisibility(.hidden)
        .task(id: isStarting) {
            isPreparingLong = false
            guard isStarting else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard Task.isCancelled == false else { return }
            await MainActor.run {
                isPreparingLong = true
            }
        }
    }

    @ViewBuilder
    private var backgroundLayer: some View {
        WavyBackground(
            backgroundShadeIntensity: 0.1,
            waveSpeedMultiplier: 0.25
        )
        .opacity(0.2)
    }

    @ViewBuilder
    private var avatarLayer: some View {
        AvatarView(
            gender: avatarGender,
            speakLevel: clampedSpeakLevel,
            control: avatarControl,
            lightIntensityMultiplier: colorScheme == .dark ? 2.5 : 4
        )
    }

    private var trimmedError: String? {
        errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    private var clampedSpeakLevel: Float {
        let level = speakAmplitude
        return Float(min(1, max(0, level)))
    }

    private var bannerContent: ChatBannerContent? {
        ChatBannerContent.fullStatus(
            statusMessage: statusMessage,
            errorMessage: trimmedError,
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

private struct ChatAvatarControls: View {
    var isRecording: Bool
    var isBusy: Bool
    var isStarting: Bool
    var isStopping: Bool
    var isInferenceRunning: Bool
    var isAssistantSpeaking: Bool
    var isPlaybackPaused: Bool
    var isPauseSupported: Bool
    var onToggleRecording: () -> Void
    var onStopInference: () -> Void
    var onToggleMute: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        VStack {
            HStack(spacing: 12) {
                micButton
                if isInferenceRunning || isAssistantSpeaking {
                    stopButton
                }
                if isAssistantSpeaking && isPauseSupported {
                    muteButton
                }
                closeButton
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background {
                Color.clear
                    .appGlassEffect(.regular, in: .rect(cornerRadius: 48))
                    .opacity(0.5)
            }
        }
        .padding(.bottom, 16)
    }

    var micButton: some View {
        Button(action: onToggleRecording) {
            let isPulsating = (isRecording || isStarting) && !isAssistantSpeaking
            Image(systemName: micButtonIcon)
                .accessibilityHidden(true)
                .listeningPulse(isActive: isPulsating)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: isBusy
                    ? .gray.opacity(0.6)
                    : isRecording
                        ? .red
                        : .blue,
                iconColor: .white
            )
        )
        .disabled(isBusy)
        .accessibilityLabel(isRecording ? "Stop voice input" : "Start voice input")
    }

    private var micButtonIcon: String {
        if isStarting {
            if #available(iOS 26, macOS 26, *) {
                return "waveform.low"
            }
            return "waveform"
        }
        if isStopping {
            return "waveform.slash"
        }
        return isRecording ? "microphone.fill" : "microphone"
    }

    var stopButton: some View {
        let isEnabled = isInferenceRunning || isAssistantSpeaking
        return Button(action: onStopInference) {
            Image(systemName: "stop.fill")
                .accessibilityHidden(true)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .gray.opacity(0.6),
                iconColor: isEnabled ? .primary : .primary.opacity(0.2)
            )
        )
        .disabled(isEnabled == false)
        .accessibilityLabel("Stop response")
    }

    var muteButton: some View {
        Button(action: onToggleMute) {
            Image(systemName: isPlaybackPaused ? "play.fill" : "pause.fill")
                .accessibilityHidden(true)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .orange,
                iconColor: .white
            )
        )
        .accessibilityLabel(isPlaybackPaused ? "Resume playback" : "Pause playback")
    }

    var closeButton: some View {
        Button(action: onCancelTap) {
            Image(systemName: "xmark")
                .accessibilityHidden(true)
        }
        .buttonStyle(
            CircleButtonStyle(color: .clear)
        )
        .accessibilityLabel("Cancel")
    }
}
