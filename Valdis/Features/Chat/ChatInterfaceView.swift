import SwiftUI

struct ChatInterfaceView: View {
    @EnvironmentObject var assistantService: AssistantService
    @State private var drafts: [DraftKey: String] = [:]
    @FocusState var composerIsFocused: Bool
    @State private var pendingClearDraftKey: DraftKey?
    @State private var lastClearedResponseId: String?

    var body: some View {
        VStack(spacing: 0) {
            if assistantService.currentConversationId != nil {
                GeometryReader { geometry in
                    ChatConversationView(
                        messages: assistantService.messages,
                        assistantState: assistantService.state,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
        .safeAreaInset(edge: .bottom) {
            ChatComposerView(
                text: draftBinding,
                isResponding: assistantService.isResponding,
                isAwaitingResponse: assistantService.isAwaitingResponse,
                canSend: canSendDraft,
                canCancel: assistantService.canCancel,
                onSend: sendMessage,
                onCancel: cancelResponse,
                focus: $composerIsFocused
            )
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            #if os(macOS)
                .padding(.bottom, 24)
            #endif
        }
        .onAppear { composerIsFocused = true }
        .onChange(of: assistantService.latestResponseId) { responseId in
            guard
                let pendingKey = pendingClearDraftKey,
                let responseId,
                responseId != lastClearedResponseId
            else { return }

            setDraft("", for: pendingKey)
            pendingClearDraftKey = nil
            lastClearedResponseId = responseId
        }
        .onChange(of: assistantService.currentConversationId) { _ in
            lastClearedResponseId = nil
            migrateDraftIfNeeded()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func sendMessage() {
        let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        assistantService.sendText(trimmed)
        pendingClearDraftKey = draftKey
        composerIsFocused = true
    }

    private func cancelResponse() {
        pendingClearDraftKey = nil
        assistantService.cancel()
    }

    private var canSendDraft: Bool {
        let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return assistantService.isResponding == false
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { draft(for: draftKey) },
            set: { setDraft($0, for: draftKey) }
        )
    }

    private var currentDraft: String {
        draft(for: draftKey)
    }

    private var draftKey: DraftKey {
        if let id = assistantService.currentConversationId {
            return .existing(id)
        }
        return .newConversation
    }

    private func draft(for key: DraftKey) -> String {
        drafts[key] ?? ""
    }

    private func setDraft(_ value: String, for key: DraftKey) {
        if value.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = value
        }
    }

    private func migrateDraftIfNeeded() {
        guard
            let id = assistantService.currentConversationId,
            pendingClearDraftKey == .newConversation,
            let pending = drafts[.newConversation],
            !pending.isEmpty
        else { return }

        drafts[.existing(id)] = pending
        drafts.removeValue(forKey: .newConversation)
        pendingClearDraftKey = .existing(id)
    }
}

extension ChatInterfaceView {
    fileprivate enum DraftKey: Hashable {
        case existing(UUID)
        case newConversation
    }
}
