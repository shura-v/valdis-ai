import ComposableArchitecture
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ChatComposerTCARenderer: View {
    private enum AttachmentLimits {
        static let maxSelectionCount = 10
    }

    let store: StoreOf<ChatConversationFeature>
    @Binding var surface: ChatSurface
    /// STT recording/transcription state/actions.
    let audioStore: StoreOf<ChatAudioFeature>
    /// TTS playback state/actions.
    let speechStore: StoreOf<ChatSpeechFeature>
    let conversationId: UUID?
    let onStopInference: () -> Void
    let onToggleMute: () -> Void
    let onToggleAudio: () -> Void

    @Query private var conversation: [Conversation]
    @State private var speechStatusValue: ChatSpeechFeature.State.Status
    @State private var isSpeechPausedValue: Bool
    @State private var audioIsRecordingValue: Bool
    @State private var audioIsStartingValue: Bool
    @State private var audioIsStoppingValue: Bool
    @State private var selectedPhotoItems: [PhotosPickerItem]

    init(
        store: StoreOf<ChatConversationFeature>,
        interaction: Binding<ChatSurface>,
        audioStore: StoreOf<ChatAudioFeature>,
        speechStore: StoreOf<ChatSpeechFeature>,
        conversationId: UUID?,
        onStopInference: @escaping () -> Void,
        onToggleMute: @escaping () -> Void,
        onToggleAudio: @escaping () -> Void
    ) {
        self.store = store
        self._surface = interaction
        self.audioStore = audioStore
        self.speechStore = speechStore
        self.conversationId = conversationId
        self.onStopInference = onStopInference
        self.onToggleMute = onToggleMute
        self.onToggleAudio = onToggleAudio
        self._speechStatusValue = State(initialValue: speechStore.withState(\.status))
        self._isSpeechPausedValue = State(initialValue: speechStore.withState(\.isPlaybackPaused))
        self._audioIsRecordingValue = State(initialValue: audioStore.withState(\.isRecording))
        self._audioIsStartingValue = State(initialValue: audioStore.withState(\.isStarting))
        self._audioIsStoppingValue = State(initialValue: audioStore.withState(\.isStopping))
        self._selectedPhotoItems = State(initialValue: [])

        if let conversationId {
            _conversation = Query(
                filter: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false }
            )
        } else {
            _conversation = Query(
                filter: #Predicate { _ in false }
            )
        }
    }

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            interaction: $surface,
            isStopInferenceEnabled: isStopEnabled,
            isPauseEnabled: speechStatusValue == .speaking,
            isEditing: isEditing,
            onSend: sendMessage,
            onStopInference: stopInference,
            onToggleMute: toggleMute,
            onCancel: cancelEdit,
            isAudioRecording: audioIsRecordingValue,
            isAudioStarting: audioIsStartingValue,
            isAudioStopping: audioIsStoppingValue,
            onStartAudio: startAudioRecording,
            onStopAudio: stopAudioRecording,
            speechStatus: speechStatusValue,
            isSpeechPaused: isSpeechPausedValue,
            onCameraTap: openCamera,
            onGalleryTap: openGallery,
            onAttachFileTap: openFileImporter
        )
        #if os(iOS)
            .fullScreenCover(isPresented: cameraPickerPresentedBinding) {
                CameraCaptureView(
                    onCancel: {
                        store.send(.setCameraPickerPresented(false))
                    },
                    onCapture: { _ in
                        store.send(.setCameraPickerPresented(false))
                    }
                )
            }
        #endif
        .photosPicker(
            isPresented: galleryPickerPresentedBinding,
            selection: $selectedPhotoItems,
            maxSelectionCount: AttachmentLimits.maxSelectionCount,
            matching: .images
        )
        .fileImporter(
            isPresented: fileImporterPresentedBinding,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            guard case let .success(urls) = result else { return }
            _ = Array(urls.prefix(AttachmentLimits.maxSelectionCount))
        }
        .onReceive(speechStore.publisher.status.removeDuplicates()) { status in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                speechStatusValue = status
            }
        }
        .onReceive(speechStore.publisher.isPlaybackPaused.removeDuplicates()) { paused in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                isSpeechPausedValue = paused
            }
        }
        .onReceive(audioStore.publisher.isRecording.removeDuplicates()) { isRecording in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                audioIsRecordingValue = isRecording
            }
        }
        .onReceive(audioStore.publisher.isStarting.removeDuplicates()) { isStarting in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                audioIsStartingValue = isStarting
            }
        }
        .onReceive(audioStore.publisher.isStopping.removeDuplicates()) { isStopping in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                audioIsStoppingValue = isStopping
            }
        }
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                store.withState(\.currentDraft)
            },
            set: {
                store.send(.updateDraft($0))
            }
        )
    }

    private func sendMessage() {
        let message = draftBinding.wrappedValue
        let isEditing = store.withState(\.isEditing)
        if isEditing {
            let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { return }
            store.send(.submitEdit(message))
            return
        }
        store.send(.sendText(message))
    }

    private func cancelEdit() {
        store.send(.cancelEdit)
    }

    private func stopOutputs() {
        onStopInference()
    }

    private func stopInference() {
        onStopInference()
    }

    private func toggleMute() {
        onToggleMute()
    }

    private func startAudioRecording() {
        onToggleAudio()
    }

    private func stopAudioRecording() {
        onToggleAudio()
    }

    private func openGallery() {
        store.send(.galleryButtonTapped)
    }

    private func openFileImporter() {
        store.send(.attachFileButtonTapped)
    }

    #if os(iOS)
        private func openCamera() {
            guard CameraCaptureView.isCameraAvailable else { return }
            store.send(.cameraButtonTapped)
        }
    #else
        private func openCamera() {}
    #endif

    private var cameraPickerPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                store.withState(\.isCameraPickerPresented)
            },
            set: { isPresented in
                store.send(.setCameraPickerPresented(isPresented))
            }
        )
    }

    private var galleryPickerPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                store.withState(\.isGalleryPickerPresented)
            },
            set: { isPresented in
                store.send(.setGalleryPickerPresented(isPresented))
            }
        )
    }

    private var fileImporterPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                store.withState(\.isFileImporterPresented)
            },
            set: { isPresented in
                store.send(.setFileImporterPresented(isPresented))
            }
        )
    }

    private var isInferenceRunning: Bool {
        conversation.first?.state == .streaming
    }

    private var isSpeechPaused: Bool {
        isSpeechPausedState
    }

    private var isStopEnabled: Bool {
        isInferenceRunning || speechStatusValue == .speaking
    }

    private var isEditing: Bool {
        store.withState(\.isEditing)
    }

    private var isSpeechPausedState: Bool {
        isSpeechPausedValue
    }
}
