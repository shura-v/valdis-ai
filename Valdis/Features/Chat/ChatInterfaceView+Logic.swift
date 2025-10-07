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
        beginStreamingAssistantMessage()
    }

    func cancelResponse() {
        assistantService.cancel()
        composerIsFocused = true
    }

    func updateStreamingAssistantMessage(with text: String) {
        if pendingAssistantMessageID == nil, isResponding {
            beginStreamingAssistantMessage(initialText: text)
        }

        guard let id = pendingAssistantMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text = text
    }

    func handleAssistantStateChange(_ state: AssistantService.State) {
        switch state {
        case .idle:
            finalizeAssistantMessage(removeIfEmpty: true)
        case .speaking, .cancelling:
            beginStreamingAssistantMessage()
        case .error:
            finalizeAssistantMessage(removeIfEmpty: true)
        default:
            break
        }
    }

    func bootstrapFromCurrentState() {
        guard messages.isEmpty else { return }

        if isResponding {
            beginStreamingAssistantMessage(initialText: assistantService.currentText)
        } else {
            let assistantText = assistantService.currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !assistantText.isEmpty else { return }
            messages.append(ChatMessage(role: .assistant, text: assistantText))
        }
    }
}

extension ChatInterfaceView {
    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSendDraft: Bool {
        guard !trimmedDraft.isEmpty else { return false }
        switch assistantService.state {
        case .initial, .idle, .error:
            return true
        case .speaking, .cancelling:
            return false
        }
    }

    var isResponding: Bool {
        switch assistantService.state {
        case .speaking, .cancelling:
            return true
        case .initial, .idle, .error:
            return false
        }
    }

    var canCancel: Bool {
        switch assistantService.state {
        case .speaking:
            return true
        default:
            return false
        }
    }

    private func beginStreamingAssistantMessage(initialText: String? = nil) {
        guard pendingAssistantMessageID == nil else { return }
        let message = ChatMessage(role: .assistant, text: initialText ?? assistantService.currentText)
        pendingAssistantMessageID = message.id
        messages.append(message)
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
}
