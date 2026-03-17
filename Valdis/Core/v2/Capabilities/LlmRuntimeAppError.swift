import Foundation

extension AppError {
    static func llmCapabilityUnavailable(_ reason: String) -> AppError {
        AppError(
            code: .provider(.capabilityUnavailable),
            context: nil,
            details: AppErrorDetails([
                "provider_error": "capability_unavailable",
                "provider_reason": reason
            ])
        )
    }
}
