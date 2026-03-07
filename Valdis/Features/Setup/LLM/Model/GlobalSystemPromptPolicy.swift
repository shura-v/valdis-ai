import Foundation

struct GlobalSystemPromptPolicy {
    static let maxChars = 4_096
    static let maxTokens = 512

    enum TokenValidationResult: Equatable {
        case valid
        case tokenizationFailed
        case exceedsLimit(actual: Int, limit: Int)
    }

    static func validateTokenLimit(tokenCount: Int?) -> TokenValidationResult {
        guard let tokenCount else {
            return .tokenizationFailed
        }
        guard tokenCount <= maxTokens else {
            return .exceedsLimit(actual: tokenCount, limit: maxTokens)
        }
        return .valid
    }
}
