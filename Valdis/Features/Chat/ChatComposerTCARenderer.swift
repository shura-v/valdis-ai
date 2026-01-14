import ComposableArchitecture
import SwiftData
import SwiftUI

struct ChatComposerTCARenderer: View {
    let store: StoreOf<ChatConversationFeature>
    @Binding var surface: ChatSurface
    let audioStore: StoreOf<ChatAudioFeature>
    let speechStore: StoreOf<ChatSpeechFeature>
    let conversationId: UUID?
    let onStopOutputs: () -> Void
    let onToggleAudio: () -> Void

    @Query private var conversation: [Conversation]

    init(
        store: StoreOf<ChatConversationFeature>,
        interaction: Binding<ChatSurface>,
        audioStore: StoreOf<ChatAudioFeature>,
        speechStore: StoreOf<ChatSpeechFeature>,
        conversationId: UUID?,
        onStopOutputs: @escaping () -> Void,
        onToggleAudio: @escaping () -> Void
    ) {
        self.store = store
        self._surface = interaction
        self.audioStore = audioStore
        self.speechStore = speechStore
        self.conversationId = conversationId
        self.onStopOutputs = onStopOutputs
        self.onToggleAudio = onToggleAudio

        if let conversationId {
            _conversation = Query(
                filter: #Predicate { $0.id == conversationId && $0.isDeleted == false }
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
            isStopEnabled: isStopControlVisible,
            isEditing: isEditing,
            onSend: sendMessage,
            onStop: stopOutputs,
            onCancel: cancelEdit,
            isAudioActive: isAudioActive,
            onStartAudio: startAudioRecording,
            onStopAudio: stopAudioRecording,
            speechStatus: speechStatus
        )
        .appComposerContainerPadding()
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
        onStopOutputs()
    }

    private func startAudioRecording() {
        onToggleAudio()
    }

    private func stopAudioRecording() {
        onToggleAudio()
    }

    private var isInferenceRunning: Bool {
        conversation.first?.state == .streaming
    }

    private var isSpeechActive: Bool {
        speechStore.withState(\.status) != .idle
    }

    private var isStopControlVisible: Bool {
        isInferenceRunning || isSpeechActive
    }

    private var isAudioActive: Bool {
        let state = audioStore.withState { store in
            store.recording.isRecording || store.isPreparing
        }
        return state
    }

    private var isEditing: Bool {
        store.withState(\.isEditing)
    }

    private var speechStatus: ChatSpeechFeature.State.Status {
        speechStore.withState(\.status)
    }
}
