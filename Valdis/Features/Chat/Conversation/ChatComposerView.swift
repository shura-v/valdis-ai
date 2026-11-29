import Foundation
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit
#endif

struct ChatComposerView: View {
    enum AttachmentActionsPolicy: Equatable {
        case supported
        case unknown
        case unsupported
    }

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
    var hasAttachments: Bool = false
    var attachmentPreviewItems: [AttachmentPreviewItem] = []
    var remainingAttachmentSlots: Int = ComposerDraft.maxAttachmentCount
    var isAttachmentIntakeInFlight: Bool = false
    var isDraftMutationLocked: Bool = false
    var attachmentActionsPolicy: AttachmentActionsPolicy = .supported
    var onCameraTap: () -> Void = {}
    var onGalleryTap: () -> Void = {}
    var onAttachFileTap: () -> Void = {}
    var onRemoveAttachmentTap: (UUID) -> Void = { _ in }
    var onPasteAttachments: ([NSItemProvider]) -> Void = { _ in }
    var onDropAttachments: ([NSItemProvider]) -> Bool = { _ in false }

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
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
        #endif
        onSend()
    }

    private func sendFromKeyboard() {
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
            #if os(macOS)
                .padding(.bottom, 8)
            #else
                .ignoresSafeArea(.container, edges: .bottom)
            #endif
    }

    private var content: some View {
        return VStack(spacing: 8) {
            VStack(spacing: 12) {
                if attachmentPreviewItems.isEmpty == false {
                    attachmentPreviews
                        .padding(.horizontal, 8)
                }

                MultilineTextInput(
                    text: $text,
                    focusBinding: $isFocused,
                    onSend: sendFromKeyboard,
                    onEscape: escapeTapped,
                    onPasteAttachments: onPasteAttachments
                )
                .disabled(isDraftMutationLocked)
                .onChange(of: isEditing) { _, newValue in
                    guard newValue else { return }
                    isFocused = true
                }
                .padding(.leading, 16)
                .padding(.trailing, 12)
                .padding(.top, attachmentPreviewItems.isEmpty ? 6 : 0)
            }
            .padding(.top, 8)

            HStack(alignment: .bottom, spacing: 8) {
                secondaryActions
                Spacer(minLength: 0)
                mainActions
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: shouldShowSend)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: AppStyles.mainContainerMaxWidth)
        .appGlassEffect(in: .rect(cornerRadius: 20))
        .onDrop(of: Self.supportedDropTypeIdentifiers, isTargeted: nil) { providers in
            onDropAttachments(providers)
        }
    }

    private var attachmentPreviews: some View {
        AttachmentStripView(
            items: attachmentPreviewItems,
            layout: .horizontal,
            allowsRemoval: true,
            isRemovalEnabled: isDraftMutationLocked == false,
            onRemove: onRemoveAttachmentTap
        )
    }

    private var secondaryActions: some View {
        HStack(spacing: 4) {
            if shouldShowAttachmentButtons {
                #if os(iOS)
                    cameraButton
                #endif
                galleryButton
                attachFileButton
            }
            if showsAttachmentSupportHelp {
                HelpButton(accessibilityLabel: "Attachment support help", sheetHeight: 220) {
                    Text("This model may not support image attachments.")
                    Text("Check the model details on the provider side before sending images.")
                }
                .padding(.leading, 6)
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
        isAudioRecording
            && (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false || hasAttachments)
    }

    private static var supportedDropTypeIdentifiers: [String] {
        [UTType.image.identifier, UTType.fileURL.identifier]
    }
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
        if text.isEmpty == false || hasAttachments {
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
        (isEditing && text.isEmpty && hasAttachments == false) || isAudioStarting || isAudioStopping
            || (isAttachmentIntakeInFlight && mainButtonMode == .send)
            || (isDraftMutationLocked && mainButtonMode == .send)
    }

    var shouldShowAttachmentIntakeProgress: Bool {
        isAttachmentIntakeInFlight
    }

    var shouldShowAttachmentButtons: Bool {
        remainingAttachmentSlots > 0 && attachmentActionsPolicy != .unsupported
    }

    var showsAttachmentSupportHelp: Bool {
        attachmentActionsPolicy == .unknown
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
