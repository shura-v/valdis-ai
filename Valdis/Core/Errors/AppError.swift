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
}

struct AppErrorUnderlying: Equatable, Sendable {
    var domain: String
    var code: Int
    var description: String
}
