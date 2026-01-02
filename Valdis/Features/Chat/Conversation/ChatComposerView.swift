import SwiftUI

struct ChatComposerView: View {
    @Binding var text: String
    @Binding var interaction: ChatInteractionMode
    @Environment(\.colorScheme) private var colorScheme

    var isStopEnabled: Bool
    var isEditing: Bool
    var onSend: () -> Void
    var onStop: () -> Void
    var onCancel: () -> Void

    @FocusState private var isFocused: Bool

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

            HStack(alignment: .bottom, spacing: 8) {
                Spacer(minLength: 0)
                if isStopEnabled {
                    stopButton
                }
                if isEditing {
                    cancelButton
                }
                mainButton
            }
        }
        .appComposerPadding()
        .appComposerMaxWidth()
       .glassEffect(in: .rect(cornerRadius: 20))
//        .appComposerBackground()
    }

    private var spacing: CGFloat {
        #if os(macOS)
            4
        #else
            0
        #endif
    }

    private var mainButton: some View {
        Button(action: {
            if text.isEmpty, isEditing == false {
                interaction = .audio
            } else {
                sendTapped()
            }
        }) {
            ZStack {
                if text.isEmpty {
                    Image(systemName: "waveform")
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity),
                                removal: .move(edge: .top).combined(with: .opacity)
                            )
                        )
                        .id("icon-audio")
                } else {
                    Image(systemName: "arrow.up")
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .bottom).combined(with: .opacity)
                            )
                        )
                        .id("icon-send")
                }
            }
            .frame(width: 24, height: 24)
            .font(.system(size: 18, weight: .semibold))
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: text.isEmpty)
        }
        .buttonBorderShape(.circle)
        .clipShape(.circle)
        .buttonStyle(.borderedProminent)
        .accessibilityLabel(text.isEmpty ? "Audio" : "Send message")
        .help(text.isEmpty ? "Switch to audio chat" : "Send message")
    }

    private var stopButton: some View {
        Button(action: onStop) {
            Image(systemName: "stop.fill")
                .accessibilityHidden(true)
                .frame(width: 24, height: 24)
                .font(.system(size: 16, weight: .semibold))
        }
        .buttonBorderShape(.circle)
        .clipShape(.circle)
        .buttonStyle(.bordered)
        .accessibilityLabel("Stop response")
        .help("Stop response")
//        .disabled(!isStopEnabled)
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
}
