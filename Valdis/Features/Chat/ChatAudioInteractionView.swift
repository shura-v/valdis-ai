import SwiftUI

struct ChatAudioInteractionView: View {
    var transcript: String
    var isTranscriptFinal: Bool
    var isRecording: Bool
    var onToggleRecording: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(displayedTranscript)
                .font(.body.weight(.medium))
                .foregroundStyle(transcriptColor)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            ChatAudioInteractionControls(
                isRecording: isRecording,
                onToggleRecording: onToggleRecording,
                onCancelTap: onCancelTap
            )
        }
        .padding(.vertical, 16)
    }

    private var displayedTranscript: String {
        transcript.isEmpty ? "Начните говорить…" : transcript
    }

    private var transcriptColor: Color {
        if transcript.isEmpty {
            return .secondary
        }
        return isTranscriptFinal ? .green : .primary
    }
}

private struct ChatAudioInteractionControls: View {
    var isRecording: Bool
    var onToggleRecording: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggleRecording) {
                Image(systemName: isRecording ? "microphone.slash.fill" : "microphone.fill")
                    .accessibilityHidden(true)
            }
            .buttonStyle(
                CircleButtonStyle(
                    color: isRecording ? .red : .blue,
                    size: 52,
                    fontSize: 20
                )
            )
            .accessibilityLabel(isRecording ? "Stop voice input" : "Start voice input")

            Button(action: onCancelTap) {
                Image(systemName: "xmark")
                    .accessibilityHidden(true)
            }
            .buttonStyle(CircleButtonStyle(color: .gray.opacity(0.4), size: 48, fontSize: 16))
            .accessibilityLabel("Cancel")
        }
    }
}
