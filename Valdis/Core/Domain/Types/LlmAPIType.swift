enum LlmAPIType: String, Codable, Hashable, Sendable, CaseIterable {
    case completions
    case responses
    case anthropic
}
