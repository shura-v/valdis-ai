import OpenAI

/// Merges adjacent system messages into a single message separated by double newlines.
/// Many local and third-party OpenAI-compatible servers reject or silently drop
/// multiple consecutive system messages, so normalization improves compatibility.
func mergeAdjacentSystemMessages(
    _ messages: [ChatQuery.ChatCompletionMessageParam]
) -> [ChatQuery.ChatCompletionMessageParam] {
    var normalized: [ChatQuery.ChatCompletionMessageParam] = []
    var pendingSystemContent: [String] = []

    func flush() {
        guard pendingSystemContent.isEmpty == false else { return }
        normalized.append(
            .system(
                .init(content: .textContent(pendingSystemContent.joined(separator: "\n\n")))
            )
        )
        pendingSystemContent.removeAll(keepingCapacity: true)
    }

    for message in messages {
        guard
            case let .system(systemMessage) = message,
            systemMessage.name == nil,
            let text = systemMessageText(from: systemMessage.content)
        else {
            flush()
            normalized.append(message)
            continue
        }
        pendingSystemContent.append(text)
    }

    flush()
    return normalized
}

private func systemMessageText(
    from content: ChatQuery.ChatCompletionMessageParam.TextContent
) -> String? {
    switch content {
    case let .textContent(text):
        return text
    case let .contentParts(parts):
        return parts.map(\.text).joined(separator: "\n\n")
    }
}
