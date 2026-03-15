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
        let images: [String]?

        init(role: Role, content: String, images: [String]? = nil) {
            self.role = role
            self.content = content
            self.images = images
        }

        init?(chunk: PromptChunk) {
            let trimmed = chunk.content.trimmingCharacters(in: .whitespacesAndNewlines)
            switch chunk.role {
            case .system:
                guard trimmed.isEmpty == false else { return nil }
                self.role = .system
            case .user:
                self.role = .user
            case .assistant:
                guard trimmed.isEmpty == false else { return nil }
                self.role = .assistant
            }
            self.content = trimmed
            self.images = nil
        }

        init?(snapshot: MessageSnapshot, content: String) {
            switch snapshot.role {
            case .user:
                self.role = .user
            case .assistant:
                self.role = .assistant
            }
            self.content = content
            self.images = nil
        }
    }

    var historyLimit: Int

    init(historyLimit: Int = 40) {
        self.historyLimit = historyLimit
    }

    func makeMessages(envelope: PromptEnvelope) -> [Message] {
        makeMessages(envelope: envelope, imageBase64ByAttachmentID: [:])
    }

    func makeMessages(
        envelope: PromptEnvelope,
        imageBase64ByAttachmentID: [UUID: String]
    ) -> [Message] {
        var messages: [Message] = []
        messages.reserveCapacity(envelope.systemPrompts.count + envelope.history.count)

        for system in envelope.systemPrompts {
            guard let message = Message(chunk: system) else { continue }
            messages.append(message)
        }

        for chunk in envelope.history {
            guard var message = Message(chunk: chunk) else { continue }
            if chunk.role == .user, imageBase64ByAttachmentID.isEmpty == false {
                let images = chunk.attachmentIDs.compactMap { imageBase64ByAttachmentID[$0] }
                if message.content.isEmpty, images.isEmpty {
                    continue
                }
                message = Message(role: .user, content: message.content, images: images.isEmpty ? nil : images)
            }
            messages.append(message)
        }

        return messages
    }
}
