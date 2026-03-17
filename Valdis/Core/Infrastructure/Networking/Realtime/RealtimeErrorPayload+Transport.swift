import Foundation

extension RealtimeErrorPayload {
    static func from(
        appError: AppError,
        requestID: String? = nil,
        fallbackDetails: [String: String] = [:]
    ) -> RealtimeErrorPayload {
        var details = fallbackDetails
        details["app_error_code"] = appError.code.stableCode
        if let context = appError.context {
            details["app_error_context"] = context.rawValue
        }
        if let appErrorDetails = appError.details {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }
        if let underlying = appError.underlying {
            details["underlying_domain"] = underlying.domain
            details["underlying_code"] = String(underlying.code)
            let description = underlying.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty == false {
                details["underlying_description"] = description
            }
        }

        return RealtimeErrorPayload(
            request_id: requestID,
            message: appError.userFacingMessage,
            details: details
        )
    }
}
