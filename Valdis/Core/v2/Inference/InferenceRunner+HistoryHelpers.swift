import Foundation

extension StatelessPromptContext {
    func latestUserChunk(from history: [MessageSnapshot]) -> PromptChunk? {
        guard let latest = history.last(where: { $0.role == .user }) else { return nil }
        let trimmed = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false || latest.attachmentIDs.isEmpty == false else { return nil }
        return PromptChunk(
            role: .user,
            content: trimmed,
            attachmentIDs: latest.attachmentIDs
        )
    }

    func latestSummaryCheckpoint(
        from history: [MessageSnapshot]
    ) -> String? {
        let trimmed = history
            .reversed()
            .first(where: { $0.kind == .summaryCheckpoint })?
            .text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, trimmed.isEmpty == false else { return nil }
        return trimmed
    }
}
