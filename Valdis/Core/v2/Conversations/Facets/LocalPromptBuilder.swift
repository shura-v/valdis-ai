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
        return makePrompt(history: ordered, params: params)
    }

    func makePrompt(
        history: [MessageSnapshot],
        params: LLMParams?
    ) -> String {
        let limit = params?.maxContextMessages ?? historyLimit
        let effectiveLimit = limit > 0 ? min(historyLimit, limit) : historyLimit
        let constrainedHistory: [MessageSnapshot]
        if effectiveLimit > 0, history.count > effectiveLimit {
            constrainedHistory = Array(history.suffix(effectiveLimit))
        } else {
            constrainedHistory = history
        }

        guard constrainedHistory.isEmpty == false else { return "" }

        var segments: [String] = []
        segments.reserveCapacity(constrainedHistory.count)
        for snapshot in constrainedHistory {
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
