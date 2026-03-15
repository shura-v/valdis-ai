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

extension GenerationError: AppErrorConvertible {
    var appError: AppError {
        let code: AppErrorCode = switch self {
        case .unsupportedLanguage:
            .inference(.unsupportedLanguage)
        case .guardrailViolation:
            .inference(.guardrailViolation)
        case .rateLimited:
            .inference(.rateLimited)
        case .concurrentRequests:
            .inference(.concurrentRequests)
        case .assetsUnavailable:
            .inference(.assetsUnavailable)
        case .decodingFailure:
            .inference(.decodingFailure)
        case .refusal:
            .inference(.refusal)
        case .unsupportedGuide:
            .inference(.unsupportedGuide)
        case .unknown:
            .unknown
        }

        return AppError(code: code)
    }
}
