import Foundation

enum GenerationError: String, Error, Sendable {
    case unsupportedLanguage
    case guardrailViolation
    case rateLimited
    case concurrentRequests
    case assetsUnavailable
    case decodingFailure
    case refusal
    case unsupportedGuide
    case unknown
}

extension ConversationErrorType {
    init(from generationError: GenerationError) {
        switch generationError {
        case .unsupportedLanguage:
            self = .unsupportedLanguage
        case .guardrailViolation:
            self = .guardrailViolation
        case .rateLimited:
            self = .rateLimited
        case .concurrentRequests:
            self = .concurrentRequests
        case .assetsUnavailable:
            self = .assetsUnavailable
        case .decodingFailure:
            self = .decodingFailure
        case .refusal:
            self = .refusal
        case .unsupportedGuide:
            self = .unsupportedGuide
        case .unknown:
            self = .failed
        }
    }

    init(from error: Error) {
        if let generation = error as? GenerationError {
            self.init(from: generation)
            return
        }
        if case .capabilityUnavailable = error as? ProviderError {
            self = .capabilityUnavailable
            return
        }
        self = .failed
    }
}
