import ComposableArchitecture
import SwiftData
import SwiftUI

struct ChatComposerTCARenderer: View {
    let store: StoreOf<ChatConversationFeature>
    @Binding var interaction: ChatInteractionMode
    let conversationId: UUID?

    @EnvironmentObject private var composerStore: ChatComposerDraftStore
    @Query private var conversation: [Conversation]
    @State private var shouldClearNewDraftOnAccept: Bool = false

    init(
        store: StoreOf<ChatConversationFeature>,
        interaction: Binding<ChatInteractionMode>,
        conversationId: UUID?
    ) {
        self.store = store
        self._interaction = interaction
        self.conversationId = conversationId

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
            interaction: $interaction,
            isStopEnabled: isInferenceRunning,
            isEditing: isEditing,
            onSend: sendMessage,
            onStop: stopInference,
            onCancel: cancelEdit
        )
        .appComposerContainerPadding()
        .onChange(of: store.withState(\.sendValidationState)) { _, newValue in
            guard case .accepted = newValue else { return }
            let activeConversationId = store.withState(\.activeConversationId)
            composerStore.clearDraft(for: activeConversationId)
            if shouldClearNewDraftOnAccept {
                composerStore.clearDraft(for: nil)
                shouldClearNewDraftOnAccept = false
            }
        }
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                let activeConversationId = store.withState(\.activeConversationId)
                return composerStore.draft(for: activeConversationId)
            },
            set: {
                let activeConversationId = store.withState(\.activeConversationId)
                composerStore.setDraft($0, for: activeConversationId)
            }
        )
    }

    private func sendMessage() {
        let message = draftBinding.wrappedValue
        let activeConversationId = store.withState(\.activeConversationId)
        let isEditing = store.withState(\.isEditing)
        if isEditing {
            let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { return }
            store.send(.submitEdit(message))
            composerStore.clearDraft(for: activeConversationId)
            return
        }
        if activeConversationId == nil {
            shouldClearNewDraftOnAccept = true
        }
        store.send(.sendText(message))
    }

    private func cancelEdit() {
        let activeConversationId = store.withState(\.activeConversationId)
        let backup = store.withState(\.editingDraftBackup)
        store.send(.cancelEdit)
        composerStore.setDraft(backup, for: activeConversationId)
    }

    private func stopInference() {
        store.send(.stopActiveInference)
    }

    private var isInferenceRunning: Bool {
        conversation.first?.state == .streaming
    }

    private var isEditing: Bool {
        store.withState(\.isEditing)
    }
}
