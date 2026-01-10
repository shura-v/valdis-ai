import SwiftUI

struct ChatAudioInteractionView: View {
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
            AudioChatBackgroundView()
                .opacity(0.5)
            AvatarView(
                gender: avatarGender,
                speakLevel: clampedSpeakLevel,
                control: avatarControl
            )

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

private struct AudioChatBackgroundView: View {
    @Environment(\.colorScheme) private var colorScheme

    private let backgroundShadeIntensity: Double = 0.75

    private let gradientStops: [Gradient.Stop] = [
        .init(
            color: Color(red: 101 / 255.0, green: 0 / 255.0, blue: 94 / 255.0, opacity: 1),
            location: 0.03
        ),
        .init(
            color: Color(red: 60 / 255.0, green: 132 / 255.0, blue: 206 / 255.0, opacity: 1),
            location: 0.38
        ),
        .init(
            color: Color(red: 48 / 255.0, green: 238 / 255.0, blue: 226 / 255.0, opacity: 1),
            location: 0.68
        ),
        .init(
            color: Color(red: 255 / 255.0, green: 25 / 255.0, blue: 25 / 255.0, opacity: 1),
            location: 0.98
        )
    ]

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let progress = loopingProgress(time: time, cycle: 15)
            ZStack {
                animatedGradient(progress: progress)

                VStack {
                    Spacer()
                    waveStack(time: time)
                        .frame(height: 280)
                        .scaleEffect(x: 2.0, y: 1, anchor: .bottom)
                        .offset(y: -8)
                }

                themeShade
            }
        }
        .allowsHitTesting(false)
    }

    private func animatedGradient(progress: Double) -> some View {
        let offset = 0.45 * sin(progress * 2 * .pi)
        return LinearGradient(
            gradient: Gradient(stops: gradientStops),
            startPoint: .init(x: -0.5 + offset, y: -0.5 + offset),
            endPoint: .init(x: 1.5 - offset, y: 1.5 - offset)
        )
        .rotationEffect(.degrees(-45))
        .scaleEffect(2.6)
    }

    private func waveStack(time: TimeInterval) -> some View {
        ZStack {
            wave(
                time: time,
                amplitude: 110,
                duration: 10,
                direction: 1,
                opacity: 0.45,
                verticalOffset: -10
            )
            wave(
                time: time,
                amplitude: 125,
                duration: 18,
                direction: -1,
                opacity: 0.55,
                verticalOffset: -30
            )
            wave(
                time: time,
                amplitude: 140,
                duration: 20,
                direction: -1,
                opacity: 0.65,
                verticalOffset: -50
            )
        }
    }

    private func wave(
        time: TimeInterval,
        amplitude: CGFloat,
        duration: TimeInterval,
        direction: Double,
        opacity: Double,
        verticalOffset: CGFloat
    ) -> some View {
        Canvas { context, size in
            var path = Path()
            let baseline = size.height * 0.45 + verticalOffset
            let wavelength = size.width / 0.95
            let phase = direction * (2 * .pi / duration) * time
            path.move(to: .init(x: 0, y: baseline))
            for x in stride(from: 0, through: size.width, by: 2) {
                let relative = x / wavelength
                let y = baseline - amplitude * CGFloat(sin(relative + phase))
                path.addLine(to: .init(x: x, y: y))
            }
            path.addLine(to: .init(x: size.width, y: size.height))
            path.addLine(to: .init(x: 0, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(.white.opacity(opacity)))
        }
    }

    private func loopingProgress(time: TimeInterval, cycle: TimeInterval) -> Double {
        let t = (time.truncatingRemainder(dividingBy: cycle)) / cycle
        if t < 0.5 {
            return t * 2
        } else {
            return (1 - t) * 2
        }
    }

    private var themeShade: some View {
        let shade: Color
        switch colorScheme {
        case .dark:
            shade = .black.opacity(backgroundShadeIntensity)
        case .light:
            shade = .white.opacity(backgroundShadeIntensity)
        @unknown default:
            shade = .black.opacity(backgroundShadeIntensity)
        }
        return shade
            .ignoresSafeArea()
            .allowsHitTesting(false)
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
            .glassEffect()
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
