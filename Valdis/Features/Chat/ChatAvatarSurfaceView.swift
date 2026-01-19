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
    var isAssistantSpeaking: Bool
    var isPlaybackPaused: Bool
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
                    onToggleRecording: onToggleRecording,
                    onStopInference: onStopInference,
                    onToggleMute: onToggleMute,
                    onCancelTap: onCancelTap
                )
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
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
              if isAssistantSpeaking {
                  muteButton
              }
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
            Image(systemName: micButtonIcon)
                .accessibilityHidden(true)
            .listeningPulse(isActive: isRecording || isStarting)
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

    private var micButtonIcon: String {
        if isStarting {
            return "waveform.low"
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
                color: isEnabled ? .orange : .gray.opacity(0.6),
                iconColor: isEnabled ? .white : .white.opacity(0.2),
                size: 48,
                fontSize: 16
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
                color: .yellow,
                iconColor: .white,
                size: 48,
                fontSize: 16
            )
        )
        .accessibilityLabel(isPlaybackPaused ? "Resume playback" : "Pause playback")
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
