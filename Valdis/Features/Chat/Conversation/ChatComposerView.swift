import SwiftUI

struct ChatComposerView: View {
    @Binding var text: String
    @Binding var interaction: ChatSurface
    @Environment(\.colorScheme) private var colorScheme

    var isStopInferenceEnabled: Bool
    var isPauseEnabled: Bool
    var isEditing: Bool
    var onSend: () -> Void
    var onStopInference: () -> Void
    var onToggleMute: () -> Void
    var onCancel: () -> Void
    var isAudioRecording: Bool
    var isAudioStarting: Bool
    var isAudioStopping: Bool
    var onStartAudio: () -> Void
    var onStopAudio: () -> Void
    var speechStatus: ChatSpeechFeature.State.Status
    var isSpeechPaused: Bool

    @FocusState private var isFocused: Bool
    private let audioIcon = "waveform"
    private var audioStartIcon: String {
        if #available(iOS 26, macOS 26, *) {
            return "waveform.low"
        }
        return "waveform"
    }
    private var audioStopIcon: String {
        if #available(iOS 26, macOS 26, *) {
            return "waveform.badge.xmark"
        }
        return "microphone.fill"
    }
    private let audioStoppingIcon = "waveform.slash"

    private func sendTapped() {
        #if os(iOS)
            isFocused = false
        #endif
        onSend()
    }

    private func escapeTapped() -> Bool {
        guard isStopInferenceEnabled else { return false }
        onStopInference()
        return true
    }

    var body: some View {
        content
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
    }

    private var content: some View {
        #if os(macOS)
            let spacing: CGFloat = 4
        #else
            let spacing: CGFloat = 0
        #endif

        return VStack(spacing: spacing) {
            MultilineTextInput(
                text: $text,
                focusBinding: $isFocused,
                onSend: sendTapped,
                onEscape: escapeTapped
            )
            .onChange(of: isEditing) { _, newValue in
                guard newValue else { return }
                isFocused = true
            }

            HStack(alignment: .bottom, spacing: 8) {
                Spacer(minLength: 0)
                if isPauseEnabled {
                    pauseResumeButton
                }
                if isStopInferenceEnabled {
                    stopButton
                }
                if isEditing {
                    cancelButton
                }
                mainButton
                if shouldShowSend {
                    sendButton
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: shouldShowSend)
        }
        #if os(macOS)
            .padding(.top, 12)
        #else
            .ignoresSafeArea(edges: .bottom)
            .padding(.top, 4)
        #endif
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: AppStyles.mainContainerMaxWidth)
        .appGlassEffect(in: .rect(cornerRadius: 20))

    }

    private enum MainButtonMode: Equatable {
        case audioStart
        case audioStarting
        case audioStop
        case audioStopping
        case send
    }

    private var mainButtonMode: MainButtonMode {
        if isAudioStopping {
            return .audioStopping
        }
        if isAudioStarting {
            return .audioStarting
        }
        if isAudioRecording {
            return .audioStop
        }
        if isEditing {
            return .send
        }
        if text.isEmpty == false {
            return .send
        }
        return .audioStart
    }

    private var mainButtonIcon: String {
        switch mainButtonMode {
        case .audioStart:
            return audioIcon
        case .audioStarting:
            return audioStartIcon
        case .audioStop:
            return audioStopIcon
        case .audioStopping:
            return audioStoppingIcon
        case .send:
            return "arrow.up"
        }
    }

    private var mainButtonTransition: AnyTransition {
        switch mainButtonMode {
        case .audioStart:
            return .move(edge: .top).combined(with: .opacity)
        case .audioStarting:
            return .move(edge: .top).combined(with: .opacity)
        case .audioStop:
            return .move(edge: .bottom).combined(with: .opacity)
        case .audioStopping:
            return .move(edge: .bottom).combined(with: .opacity)
        case .send:
            return .move(edge: .bottom).combined(with: .opacity)
        }
    }

    private var mainButtonAccessibility: String {
        switch mainButtonMode {
        case .audioStart:
            return "Start audio input"
        case .audioStarting:
            return "Starting audio input"
        case .audioStop:
            return "Stop audio input"
        case .audioStopping:
            return "Stopping audio input"
        case .send:
            return "Send message"
        }
    }

    private var mainButtonHelp: String {
        switch mainButtonMode {
        case .audioStart:
            return "Start audio input"
        case .audioStarting:
            return "Starting audio input"
        case .audioStop:
            return "Stop audio input"
        case .audioStopping:
            return "Stopping audio input"
        case .send:
            return "Send message"
        }
    }

    private func mainButtonAction() {
        switch mainButtonMode {
        case .audioStart:
            onStartAudio()
        case .audioStarting:
            return
        case .audioStop:
            onStopAudio()
        case .audioStopping:
            return
        case .send:
            sendTapped()
        }
    }

    private var isMainButtonDisabled: Bool {
        (isEditing && text.isEmpty) || isAudioStarting || isAudioStopping
    }

    private var isMainButtonBusy: Bool {
        isAudioStarting || isAudioStopping
    }

    private var shouldShowSend: Bool {
        isAudioRecording && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

extension ChatComposerView {
    fileprivate var stopButton: some View {
        Button(action: onStopInference) {
            Image(systemName: "stop.fill")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .gray.opacity(0.15),
                iconColor: .white,
                size: .small
            )
        )
        .accessibilityLabel("Stop response or playback")
        .help("Stop response or playback")
    }

    fileprivate var cancelButton: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .gray.opacity(0.15),
                iconColor: .white,
                size: .small,
            )
        )
        .accessibilityLabel("Cancel edit")
        .help("Cancel edit")
    }

    fileprivate var pauseResumeButton: some View {
        Button(action: onToggleMute) {
            Image(systemName: isSpeechPaused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .clear,
                iconColor: .white,
                size: .small
            )
        )
        .accessibilityLabel(isSpeechPaused ? "Resume playback" : "Pause playback")
        .help(isSpeechPaused ? "Resume playback" : "Pause playback")
    }

    fileprivate var sendButton: some View {
        Button(action: sendTapped) {
            Image(systemName: "arrow.up")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .accentColor,
                iconColor: .white,
                size: .small
            )
        )
        .accessibilityLabel("Send message")
        .help("Send message")
    }

    fileprivate var mainButtonColor: Color? {
        switch mainButtonMode {
        case .audioStop:
            return isPauseEnabled ? .orange : .red
        case .audioStopping:
            return .red.opacity(0.5)
        case .audioStart, .audioStarting, .send:
            return .accentColor
        }
    }

    @ViewBuilder
    private var mainButton: some View {
        Button(action: mainButtonAction) {
            ZStack {
                Image(systemName: mainButtonIcon)
                    .transition(mainButtonTransition)
                    .id(mainButtonIcon)
                    .listeningPulse(
                        isActive: !isPauseEnabled && (mainButtonMode == .audioStop || mainButtonMode == .audioStarting)
                    )
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: mainButtonMode)
        }
        .buttonStyle(
            CircleButtonStyle(
                color: mainButtonColor,
                iconColor: .white,
                size: .small
            )
        )
        .accessibilityLabel(mainButtonAccessibility)
        .help(mainButtonHelp)
        .disabled(isMainButtonDisabled)
        .opacity(isMainButtonDisabled ? 0.3 : 1)
    }
}
