import Foundation

struct AppError: Error, LocalizedError, Equatable, Sendable {
    var code: AppErrorCode
    var context: AppErrorContext?
    var details: AppErrorDetails?
    var underlying: AppErrorUnderlying?

    var summary: String {
        code.summary
    }

    var recovery: String? {
        code.recovery
    }

    var userFacingMessage: String {
        if let recovery, recovery.isEmpty == false {
            return "\(summary) \(recovery)"
        }
        return summary
    }

    var errorDescription: String? {
        userFacingMessage
    }

    var debugDetails: String? {
        var parts: [String] = []
        if let details, details.isEmpty == false {
            parts.append(details.formattedDescription)
        }
        if let underlying {
            parts.append("domain=\(underlying.domain)")
            parts.append("code=\(underlying.code)")
            let description = underlying.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty == false {
                parts.append("description=\(description)")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func from(_ error: Error, context: AppErrorContext? = nil) -> AppError {
        if error is CancellationError {
            return AppError(code: cancellationCode(for: context), context: context)
        }

        if var appError = error as? AppError {
            if appError.context == nil {
                appError.context = context
            }
            return appError
        }

        if var appError = (error as? any AppErrorConvertible)?.appError {
            if appError.context == nil {
                appError.context = context
            }
            return appError
        }

        let nsError = error as NSError
        let description: String = {
            if let localized = (error as? LocalizedError)?.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
               localized.isEmpty == false {
                return localized
            }
            if let explicit = nsError.userInfo[NSLocalizedDescriptionKey] as? String,
               explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                return explicit
            }
            if error is DecodingError
                || (type(of: error) is any CustomStringConvertible.Type && !(type(of: error) is NSError.Type)) {
                let swiftDescription = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
                if swiftDescription.isEmpty == false {
                    return swiftDescription
                }
            }
            return nsError.localizedDescription
        }()
        let code = mapCode(from: nsError, description: description, context: context)
        return AppError(
            code: code,
            context: context,
            details: nil,
            underlying: AppErrorUnderlying(
                domain: nsError.domain,
                code: nsError.code,
                description: description
            )
        )
    }

    static func from(realtimePayload payload: RealtimeErrorPayload) -> AppError {
        if let appError = typedFrom(realtimePayload: payload) {
            return appError
        }

        return fromUntypedRealtimePayload(payload)
    }

    func realtimePayload(
        requestID: String? = nil,
        extraDetails: [String: String] = [:]
    ) -> RealtimeErrorPayload {
        var details = extraDetails
        details["app_error_code"] = code.stableCode
        if let context {
            details["app_error_context"] = context.rawValue
        }
        if let appErrorDetails = detailsOrNil {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }
        if let underlying {
            details["underlying_domain"] = underlying.domain
            details["underlying_code"] = String(underlying.code)
            let description = underlying.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if description.isEmpty == false {
                details["underlying_description"] = description
            }
        }

        return RealtimeErrorPayload(
            request_id: requestID,
            message: userFacingMessage,
            details: details
        )
    }

    static func fromUntypedRealtimePayload(
        _ payload: RealtimeErrorPayload,
        context: AppErrorContext? = .realtimeWebSocket
    ) -> AppError {
        AppError(
            code: .realtime(.serverError),
            context: context,
            details: AppErrorDetails(payload.details),
            underlying: AppErrorUnderlying(
                domain: "realtime.error",
                code: 0,
                description: payload.message
            )
        )
    }

    private static func underlying(fromRealtimePayloadDetails details: [String: String]) -> AppErrorUnderlying? {
        guard let domain = details["underlying_domain"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              domain.isEmpty == false,
              let rawCode = details["underlying_code"],
              let code = Int(rawCode) else {
            return nil
        }

        let description = details["underlying_description"] ?? ""
        return AppErrorUnderlying(
            domain: domain,
            code: code,
            description: description
        )
    }

    private static func typedFrom(realtimePayload payload: RealtimeErrorPayload) -> AppError? {
        guard let stableCode = payload.details["app_error_code"],
              let code = AppErrorCode(stableCode: stableCode) else {
            return nil
        }

        let context = payload.details["app_error_context"].flatMap(AppErrorContext.init(rawValue:))
        return AppError(
            code: code,
            context: context,
            details: AppErrorDetails(payload.details),
            underlying: underlying(fromRealtimePayloadDetails: payload.details)
        )
    }

    private var detailsOrNil: AppErrorDetails? {
        guard let details, details.isEmpty == false else { return nil }
        return details
    }
}

struct AppErrorUnderlying: Equatable, Sendable {
    var domain: String
    var code: Int
    var description: String

    fileprivate init(domain: String, code: Int, description: String) {
        self.domain = domain
        self.code = code
        self.description = description
    }
}
