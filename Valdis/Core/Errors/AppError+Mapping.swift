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

    static func mapCode(from error: NSError, context: AppErrorContext?) -> AppErrorCode {
        switch error.domain {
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
