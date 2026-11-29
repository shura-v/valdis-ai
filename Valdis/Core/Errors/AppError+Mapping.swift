import Foundation

protocol AppErrorConvertible: Error {
    var appError: AppError { get }
}

extension AppError {
    static func fromStatusCode(_ statusCode: Int, context: AppErrorContext? = nil) -> AppError {
        let code: AppErrorCode
        switch statusCode {
        case 400:
            code = .inference(.invalidRequest)
        case 401:
            code = .auth(.unauthorized)
        case 403:
            code = .auth(.forbidden)
        case 500:
            code = .network(.internalServerError)
        case 408, 504:
            code = .network(.timedOut)
        case 429:
            code = .inference(.rateLimited)
        default:
            code = .provider(.operationFailed)
        }

        return AppError(code: code, context: context)
    }

    static func mapCode(from error: NSError, description: String = "", context: AppErrorContext?) -> AppErrorCode {
        switch error.domain {
        case "AsyncHTTPClient.HTTPClientError":
            return mapAsyncHTTPClientErrorCode(description: description, context: context)

        case NSPOSIXErrorDomain:
            switch error.code {
            case 57:
                return .realtime(.socketNotConnected)
            case 61:
                return .realtime(.connectionRefused)
            case 54:
                return .network(.connectionLost)
            default:
                return .unknown
            }

        case NSURLErrorDomain:
            switch error.code {
            case NSURLErrorNotConnectedToInternet:
                return .network(.unreachable)
            case NSURLErrorCannotConnectToHost:
                return context == .realtimeWebSocket ? .realtime(.connectionRefused) : .network(.unreachable)
            case NSURLErrorNetworkConnectionLost:
                return .network(.connectionLost)
            case NSURLErrorTimedOut:
                return .network(.timedOut)
            case NSURLErrorBadServerResponse:
                return context == .realtimeWebSocket ? .realtime(.handshakeBadResponse) : .unknown
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid:
                return .network(.tlsFailure)
            default:
                return .unknown
            }

        default:
            return .unknown
        }
    }

    private static func mapAsyncHTTPClientErrorCode(
        description: String,
        context: AppErrorContext?
    ) -> AppErrorCode {
        let lower = description.lowercased()
        if lower.contains("readtimeout")
            || lower.contains("writetimeout")
            || lower.contains("connecttimeout")
            || lower.contains("deadlineexceeded")
            || lower.contains("getconnectionfrompooltimeout")
            || lower.contains("sockshandshaketimeout")
            || lower.contains("httpproxyhandshaketimeout")
        {
            return .network(.timedOut)
        }
        if lower.contains("tlshandshaketimeout") {
            return .network(.tlsFailure)
        }
        if lower.contains("remoteconnectionclosed") || lower.contains("uncleanshutdown") {
            return .network(.connectionLost)
        }
        if lower.contains("cancelled") {
            return cancellationCode(for: context)
        }
        if lower.contains("invalidurl")
            || lower.contains("emptyhost")
            || lower.contains("emptyscheme")
            || lower.contains("unsupportedscheme")
        {
            return .provider(.invalidBaseURL)
        }
        return .unknown
    }

    static func cancellationCode(for context: AppErrorContext?) -> AppErrorCode {
        switch context {
        case .realtimeWebSocket:
            return .realtime(.socketNotConnected)
        case nil:
            return .inference(.cancelled)
        default:
            return .unknown
        }
    }
}
