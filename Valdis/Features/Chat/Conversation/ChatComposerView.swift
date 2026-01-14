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
    var isAudioActive: Bool
    var onStartAudio: () -> Void
    var onStopAudio: () -> Void
    var speechStatus: ChatSpeechFeature.State.Status
    var isSpeechPaused: Bool

    @FocusState private var isFocused: Bool
    private let audioIcon = "waveform"
    private let audioStopIcon = "waveform.badge.xmark"

    private func sendTapped() {
        #if os(iOS)
            isFocused = false
        #endif
        onSend()
    }

    var body: some View {
        VStack(spacing: spacing) {
            MultilineTextInput(
                text: $text,
                focusBinding: $isFocused,
                onSend: sendTapped
            )
            .onChange(of: isEditing) { _, newValue in
                guard newValue else { return }
                isFocused = true
            }

            HStack(alignment: .bottom, spacing: 12) {
                HStack(alignment: .bottom, spacing: 8) {
                    if isStopInferenceEnabled {
                        stopButton
                    }
                    if isPauseEnabled {
                        pauseButton
                    }
                    if isEditing {
                        cancelButton
                    }
                }
                Spacer(minLength: 0)
                mainButton
            }
        }
        .appComposerPadding()
        .frame(maxWidth: AppStyles.mainContainerMaxWidth)
        .glassEffect(in: .rect(cornerRadius: 20))
    }

    private var spacing: CGFloat {
        #if os(macOS)
            4
        #else
            0
        #endif
    }

    @ViewBuilder
    private var mainButton: some View {
        let button = Button(action: mainButtonAction) {
            ZStack {
                Image(systemName: mainButtonIcon)
                    .transition(mainButtonTransition)
                    .id(mainButtonIcon)
            }
            .frame(width: 24, height: 24)
            .font(.system(size: 18, weight: .semibold))
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: mainButtonMode)
        }
        .buttonBorderShape(.circle)
            .clipShape(.circle)
            .accessibilityLabel(mainButtonAccessibility)
            .help(mainButtonHelp)
            .disabled(isEditing && text.isEmpty)

        button
            .buttonStyle(.borderedProminent)
            .tint(mainButtonMode == .audioStop ? .red : .accentColor)
    }

    private var stopButton: some View {
        Button(action: onStopInference) {
            Image(systemName: "stop.fill")
                .accessibilityHidden(true)
                .frame(width: 24, height: 24)
                .font(.system(size: 16, weight: .semibold))
        }
        .buttonBorderShape(.circle)
        .clipShape(.circle)
        .buttonStyle(.bordered)
        .accessibilityLabel("Stop response or playback")
        .help("Stop response or playback")
    }

    private var pauseButton: some View {
        Button(action: onToggleMute) {
            Image(systemName: isSpeechPaused ? "play.fill" : "pause.fill")
                .accessibilityHidden(true)
                .frame(width: 24, height: 24)
                .font(.system(size: 16, weight: .semibold))
        }
        .buttonBorderShape(.circle)
        .clipShape(.circle)
        .buttonStyle(.bordered)
        .accessibilityLabel(isSpeechPaused ? "Resume playback" : "Pause playback")
        .help(isSpeechPaused ? "Resume playback" : "Pause playback")
    }

    private var cancelButton: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
                .accessibilityHidden(true)
                .frame(width: 24, height: 24)
                .font(.system(size: 16, weight: .semibold))
        }
        .buttonBorderShape(.circle)
        .clipShape(.circle)
        .buttonStyle(.bordered)
        .accessibilityLabel("Cancel edit")
        .help("Cancel edit")
    }

    private enum MainButtonMode: Equatable {
        case audioStart
        case audioStop
        case send
    }

    private var mainButtonMode: MainButtonMode {
        if isAudioActive {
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
        case .audioStop:
            return audioStopIcon
        case .send:
            return "arrow.up"
        }
    }

    private var mainButtonTransition: AnyTransition {
        switch mainButtonMode {
        case .audioStart:
            return .move(edge: .top).combined(with: .opacity)
        case .audioStop:
            return .move(edge: .bottom).combined(with: .opacity)
        case .send:
            return .move(edge: .bottom).combined(with: .opacity)
        }
    }

    private var mainButtonAccessibility: String {
        switch mainButtonMode {
        case .audioStart:
            return "Start audio input"
        case .audioStop:
            return "Stop audio input"
        case .send:
            return "Send message"
        }
    }

    private var mainButtonHelp: String {
        switch mainButtonMode {
        case .audioStart:
            return "Start audio input"
        case .audioStop:
            return "Stop audio input"
        case .send:
            return "Send message"
        }
    }

    private func mainButtonAction() {
        switch mainButtonMode {
        case .audioStart:
            onStartAudio()
        case .audioStop:
            onStopAudio()
        case .send:
            sendTapped()
        }
    }
}
