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

        init?(chunk: PromptChunk) {
            let trimmed = chunk.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { return nil }
            switch chunk.role {
            case .system:
                self.role = .system
            case .user:
                self.role = .user
            case .assistant:
                self.role = .assistant
            }
            self.content = trimmed
        }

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

    func makeMessages(envelope: PromptEnvelope) -> [Message] {
        var messages: [Message] = []
        messages.reserveCapacity(envelope.systemPrompts.count + envelope.history.count)

        for system in envelope.systemPrompts {
            guard let message = Message(chunk: system) else { continue }
            messages.append(message)
        }

        for chunk in envelope.history {
            guard let message = Message(chunk: chunk) else { continue }
            messages.append(message)
        }

        return messages
    }

}
