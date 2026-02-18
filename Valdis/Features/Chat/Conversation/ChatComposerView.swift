import Foundation
import SwiftUI
#if os(macOS)
    import AppKit
#endif

struct ComposerAttachmentPreviewItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
}

private struct ComposerAttachmentPreviewSheetItem: Identifiable {
    let id: UUID
    let url: URL
}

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
    var attachmentPreviewItems: [ComposerAttachmentPreviewItem] = []
    var remainingAttachmentSlots: Int = ComposerDraft.maxAttachmentCount
    var isAttachmentIntakeInFlight: Bool = false
    var isDraftMutationLocked: Bool = false
    var onCameraTap: () -> Void = {}
    var onGalleryTap: () -> Void = {}
    var onAttachFileTap: () -> Void = {}
    var onRemoveAttachmentTap: (UUID) -> Void = { _ in }

    @FocusState private var isFocused: Bool
    @State private var selectedAttachmentPreviewItem: ComposerAttachmentPreviewSheetItem?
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
            if attachmentPreviewItems.isEmpty == false {
                attachmentPreviews
            }

            MultilineTextInput(
                text: $text,
                focusBinding: $isFocused,
                onSend: sendTapped,
                onEscape: escapeTapped
            )
            .disabled(isDraftMutationLocked)
            .onChange(of: isEditing) { _, newValue in
                guard newValue else { return }
                isFocused = true
            }
            .padding(.top, 4)

            HStack(alignment: .bottom, spacing: 8) {
                secondaryActions
                Spacer(minLength: 0)
                mainActions
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: shouldShowSend)
        }
        #if os(macOS)
            .padding(.top, 8)
        #else
            .ignoresSafeArea(edges: .bottom)
        #endif
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: AppStyles.mainContainerMaxWidth)
        .appGlassEffect(in: .rect(cornerRadius: 20))

    }

    private var attachmentPreviews: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 8) {
                ForEach(attachmentPreviewItems) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            selectedAttachmentPreviewItem = .init(id: item.id, url: item.url)
                        } label: {
                            AsyncImage(url: item.url) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFill()
                                default:
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.secondary.opacity(0.14))
                                }
                            }
                            .frame(width: 128, height: 128)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.2), lineWidth: 0.5)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open attachment preview")
                        .help("Open attachment preview")

                        Button {
                            onRemoveAttachmentTap(item.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .padding(4)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(isDraftMutationLocked)
                        .accessibilityLabel("Remove attachment")
                        .help("Remove attachment")
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .sheet(item: $selectedAttachmentPreviewItem) { item in
            ComposerAttachmentPreviewSheet(url: item.url)
        }
        #if os(iOS)
            .padding(.top, 8)
        #endif
    }

    private var secondaryActions: some View {
        HStack(spacing: 6) {
            if remainingAttachmentSlots > 0 {
                #if os(iOS)
                    cameraButton
                #endif
                galleryButton
                attachFileButton
            }
            if shouldShowAttachmentIntakeProgress {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
                    .accessibilityLabel("Attachment intake in progress")
                    .help("Attachment intake in progress")
            }
        }
    }

    private var mainActions: some View {
        Group {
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
    }

    private var shouldShowSend: Bool {
        isAudioRecording && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

private struct ComposerAttachmentPreviewSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                #if os(macOS)
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close preview")
                        .help("Close preview")

                        Spacer()

                        Button("Open in Preview") {
                            openInPreview()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                #endif

                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                    case .failure:
                        ContentUnavailableView("Failed to load image", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.white)
                    default:
                        ProgressView()
                            .progressViewStyle(.circular)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 0.5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        #if os(macOS)
            .frame(minWidth: 760, idealWidth: 980, minHeight: 560, idealHeight: 720)
        #endif
    }

    #if os(macOS)
        private func openInPreview() {
            guard let previewAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview")
            else {
                NSWorkspace.shared.open(url)
                return
            }

            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: previewAppURL, configuration: configuration)
        }
    #endif
}

/// Secondary action buttons.
extension ChatComposerView {
    var cameraButton: some View {
        Button(action: onCameraTap) {
            Image(systemName: "camera")
        }
        .buttonStyle(RectangleButtonStyle())
        .disabled(isAttachmentIntakeInFlight || isDraftMutationLocked)
        .accessibilityLabel("Open camera")
        .help("Open camera")
    }

    var galleryButton: some View {
        Button(action: onGalleryTap) {
            Image(systemName: "photo")
        }
        .buttonStyle(RectangleButtonStyle())
        .disabled(isAttachmentIntakeInFlight || isDraftMutationLocked)
        .accessibilityLabel("Open gallery")
        .help("Open gallery")
    }

    var attachFileButton: some View {
        Button(action: onAttachFileTap) {
            Image(systemName: "paperclip")
        }
        .buttonStyle(RectangleButtonStyle())
        .disabled(isAttachmentIntakeInFlight || isDraftMutationLocked)
        .accessibilityLabel("Attach file")
        .help("Attach file")
    }
}

/// Main action buttons.
extension ChatComposerView {
    enum MainButtonMode: Equatable {
        case audioStart
        case audioStarting
        case audioStop
        case audioStopping
        case send
    }

    var mainButtonMode: MainButtonMode {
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

    var mainButtonIcon: String {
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

    var mainButtonTransition: AnyTransition {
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

    var mainButtonAccessibility: String {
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

    var mainButtonHelp: String {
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

    func mainButtonAction() {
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

    var isMainButtonDisabled: Bool {
        (isEditing && text.isEmpty) || isAudioStarting || isAudioStopping
            || (isAttachmentIntakeInFlight && mainButtonMode == .send)
            || (isDraftMutationLocked && mainButtonMode == .send)
    }

    var shouldShowAttachmentIntakeProgress: Bool {
        isAttachmentIntakeInFlight
    }

    var isMainButtonBusy: Bool {
        isAudioStarting || isAudioStopping
    }

    var stopButton: some View {
        Button(action: onStopInference) {
            Image(systemName: "stop.fill")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .gray.opacity(0.15),
                size: .small
            )
        )
        .accessibilityLabel("Stop response or playback")
        .help("Stop response or playback")
    }

    var cancelButton: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .gray.opacity(0.15),
                size: .small,
            )
        )
        .accessibilityLabel("Cancel edit")
        .help("Cancel edit")
    }

    var pauseResumeButton: some View {
        Button(action: onToggleMute) {
            Image(systemName: isSpeechPaused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(
            CircleButtonStyle(
                color: .clear,
                size: .small
            )
        )
        .accessibilityLabel(isSpeechPaused ? "Resume playback" : "Pause playback")
        .help(isSpeechPaused ? "Resume playback" : "Pause playback")
    }

    var sendButton: some View {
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
        .disabled(isAttachmentIntakeInFlight || isDraftMutationLocked)
        .opacity((isAttachmentIntakeInFlight || isDraftMutationLocked) ? 0.3 : 1)
    }

    var mainButtonColor: Color? {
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
    var mainButton: some View {
        Button(action: mainButtonAction) {
            ZStack {
                Image(systemName: mainButtonIcon)
                    .transition(mainButtonTransition)
                    .id(mainButtonIcon)
                    .listeningPulse(
                        isActive: mainButtonMode == .audioStop || mainButtonMode == .audioStarting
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
