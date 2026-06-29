import Foundation

struct OllamaPromptBuilder: LlmPromptBuilder {
    struct Message: Codable, Equatable, Sendable {
        struct ToolCall: Codable, Equatable, Sendable {
            struct Function: Codable, Equatable, Sendable {
                let name: String
                let arguments: JSONValue
            }

            let function: Function
        }

        enum Role: String, Codable, Sendable {
            case system
            case user
            case assistant
            case tool
        }

        let role: Role
        let content: String
        let images: [String]?
        let toolCalls: [ToolCall]?

        enum CodingKeys: String, CodingKey {
            case role
            case content
            case images
            case toolCalls = "tool_calls"
        }

        init(role: Role, content: String, images: [String]? = nil, toolCalls: [ToolCall]? = nil) {
            self.role = role
            self.content = content
            self.images = images
            self.toolCalls = toolCalls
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
            self.toolCalls = nil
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
            self.toolCalls = nil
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

        return mergeAdjacentSystemMessages(messages)
    }

    func mergeAdjacentSystemMessages(_ messages: [Message]) -> [Message] {
        var normalized: [Message] = []
        var pendingSystemMessages: [String] = []

        func flushPendingSystemMessages() {
            guard pendingSystemMessages.isEmpty == false else { return }
            normalized.append(
                Message(
                    role: .system,
                    content: pendingSystemMessages.joined(separator: "\n\n")
                )
            )
            pendingSystemMessages.removeAll(keepingCapacity: true)
        }

        for message in messages {
            if message.role == .system, message.images == nil, message.toolCalls == nil {
                pendingSystemMessages.append(message.content)
            } else {
                flushPendingSystemMessages()
                normalized.append(message)
            }
        }

        flushPendingSystemMessages()
        return normalized
    }
}
