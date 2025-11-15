import Foundation

struct OllamaPromptBuilder: LlmPromptBuilder {
    struct Message: Codable, Equatable, Sendable {
        enum Role: String, Codable, Sendable {
            case system
            case user
            case assistant
        }

        let role: Role
        let content: String

        init?(snapshot: MessageSnapshot, content: String) {
            switch snapshot.role {
            case .user:
                self.role = .user
            case .assistant:
                self.role = .assistant
            }
            self.content = content
        }
    }

    var historyLimit: Int

    init(historyLimit: Int = 40) {
        self.historyLimit = historyLimit
    }

    func makeMessages(
        history: [MessageSnapshot],
        params: LLMParams?
    ) -> [Message] {
        let limit = params?.maxContextMessages ?? historyLimit
        let effectiveLimit = limit > 0 ? min(historyLimit, limit) : historyLimit
        let constrainedHistory: [MessageSnapshot]
        if effectiveLimit > 0, history.count > effectiveLimit {
            constrainedHistory = Array(history.suffix(effectiveLimit))
        } else {
            constrainedHistory = history
        }

        var messages: [Message] = []
        messages.reserveCapacity(constrainedHistory.count)

        for snapshot in constrainedHistory {
            let trimmed = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { continue }
            guard let mapped = Message(snapshot: snapshot, content: trimmed) else { continue }
            messages.append(mapped)
        }

        return messages
    }
}
