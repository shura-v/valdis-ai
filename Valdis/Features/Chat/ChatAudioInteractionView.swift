import SwiftUI

struct ChatAudioInteractionView: View {
    var transcript: String
    var isTranscriptFinal: Bool
    var isRecording: Bool
    var isPreparing: Bool
    var errorMessage: String?
    var onToggleRecording: () -> Void
    var onCancelTap: () -> Void

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(displayedTranscript)
                    .font(.body.weight(.medium))
                    .foregroundStyle(transcriptColor)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 32)

                ChatAudioInteractionControls(
                    isRecording: isRecording,
                    isBusy: isPreparing,
                    onToggleRecording: onToggleRecording,
                    onCancelTap: onCancelTap
                )
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxHeight: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 24)

            if let errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.body.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.primary)
                }
                .padding(20)
                .frame(maxWidth: 360)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            } else if isPreparing {
                VStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                    Text("Preparing speech…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var displayedTranscript: String {
        transcript.isEmpty ? "Start speaking…" : transcript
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
