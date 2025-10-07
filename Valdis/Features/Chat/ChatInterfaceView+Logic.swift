import SwiftUI

extension ChatInterfaceView {
    func sendMessage() {
        guard canSendDraft else { return }

        let messageText = trimmedDraft
        let userMessage = ChatMessage(role: .user, text: messageText)
        messages.append(userMessage)
        draft = ""
        composerIsFocused = true

        assistantService.sendText(messageText)
    }

    func cancelResponse() {
        assistantService.cancel()
        composerIsFocused = true
    }

    func handleAssistantMessageChange(_ message: ChatMessage?) {
        guard let message else {
            finalizeAssistantMessage(removeIfEmpty: true)
            return
        }

        if let pendingId = pendingAssistantMessageID, pendingId != message.id {
            finalizeAssistantMessage(removeIfEmpty: true)
        }

        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            messages[index] = message
        } else {
            messages.append(message)
        }

        if message.state?.isActive == true {
            pendingAssistantMessageID = message.id
        } else {
            pendingAssistantMessageID = nil
            if message.state == .idle,
               message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.removeAll { $0.id == message.id }
            }
        }
    }

    func bootstrapFromCurrentState() {
        guard messages.isEmpty else { return }

        handleAssistantMessageChange(assistantService.currentMessage)
    }
}

extension ChatInterfaceView {
    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSendDraft: Bool {
        guard !trimmedDraft.isEmpty else { return false }
        guard let state = chatState else { return true }
        switch state {
        case .idle, .error:
            return true
        case .speaking, .cancelling:
            return false
        }
    }

    var isResponding: Bool {
        chatState?.isActive ?? false
    }

    var canCancel: Bool {
        chatState == .speaking
    }

    private func finalizeAssistantMessage(removeIfEmpty: Bool) {
        guard let id = pendingAssistantMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else {
            pendingAssistantMessageID = nil
            return
        }

        let text = messages[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        if removeIfEmpty && text.isEmpty {
            messages.remove(at: index)
        }
        pendingAssistantMessageID = nil
    }

    private var chatState: ChatMessage.State? {
        messages.last?.state
    }
}
