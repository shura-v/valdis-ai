import SwiftUI

struct ChatAudioInteractionControlsView: View {
    var onMicrophoneTap: () -> Void
    var onStopTap: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onMicrophoneTap) {
                Image(systemName: "microphone.fill")
                    .accessibilityHidden(true)
            }
            .buttonStyle(CircleButtonStyle(color: .blue, size: 48, fontSize: 20))
            .accessibilityLabel("Start voice input")

            Button(action: onStopTap) {
                Image(systemName: "microphone.slash.fill")
                    .accessibilityHidden(true)
            }
            .buttonStyle(CircleButtonStyle(color: .red, size: 48, fontSize: 20))
            .accessibilityLabel("Mute microphone")

            Button(action: onCancelTap) {
                Image(systemName: "xmark")
                    .accessibilityHidden(true)
            }
            .buttonStyle(CircleButtonStyle(color: .gray.opacity(0.4), size: 48, fontSize: 16))
            .accessibilityLabel("Cancel")
        }
    }
}
