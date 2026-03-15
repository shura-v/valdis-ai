import Foundation

extension AppError {
    private static func llmOperationFailureCode(for reason: String) -> AppErrorCode {
        let normalized = reason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normalized.contains("missing api key") {
            return .provider(.apiKeyMissing)
        }
        if normalized.contains("invalid base url") {
            return .provider(.invalidBaseURL)
        }
        if normalized.contains("invalid response") {
            return .provider(.invalidResponse)
        }
        if normalized.contains("empty model list") {
            return .provider(.emptyModelList)
        }
        if normalized.contains("returned empty content")
            || normalized.contains("returned no content")
            || normalized.contains("empty assistant content")
        {
            return .provider(.emptyAssistantContent)
        }
        return .provider(.operationFailed)
    }

    static func llmCapabilityUnavailable(_ reason: String) -> AppError {
        AppError(
            code: .provider(.capabilityUnavailable),
            context: nil,
            details: AppErrorDetails([
                "provider_error": "capability_unavailable",
                "provider_reason": reason
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.LlmRuntime",
                code: 1,
                description: reason
            )
        )
    }

    static func llmOperationFailed(_ reason: String) -> AppError {
        AppError(
            code: llmOperationFailureCode(for: reason),
            context: nil,
            details: AppErrorDetails([
                "provider_error": "operation_failed",
                "provider_reason": reason
            ]),
            underlying: AppErrorUnderlying(
                domain: "Valdis.LlmRuntime",
                code: 0,
                description: reason
            )
        )
    }
}
