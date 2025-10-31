import Foundation

struct LocalPromptBuilder: Sendable {
    var historyLimit: Int
    var separator: String
    var includeRolePrefix: Bool

    init(historyLimit: Int = 40, separator: String = "\n\n", includeRolePrefix: Bool = true) {
        self.historyLimit = historyLimit
        self.separator = separator
        self.includeRolePrefix = includeRolePrefix
    }

    func makePrompt(
        messageRepo: MessageRepo,
        conversationId: UUID,
        params: LLMParams?
    ) async throws -> String {
        let ordered = try await messageRepo.orderedMessages(conversationId: conversationId)
        let history: [MessageSnapshot]
        let limit = params?.maxContextMessages ?? historyLimit
        let effectiveLimit = limit > 0 ? min(historyLimit, limit) : historyLimit
        if effectiveLimit > 0, ordered.count > effectiveLimit {
            history = Array(ordered.suffix(effectiveLimit))
        } else {
            history = ordered
        }

        guard history.isEmpty == false else { return "" }

        var segments: [String] = []
        segments.reserveCapacity(history.count)
        for snapshot in history {
            let trimmed = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { continue }
            if includeRolePrefix {
                let prefix: String
                switch snapshot.role {
                case .user:
                    prefix = "User"
                case .assistant:
                    prefix = "Assistant"
                }
                segments.append("\(prefix): \(trimmed)")
            } else {
                segments.append(trimmed)
            }
        }
        return segments.joined(separator: separator)
    }
}
