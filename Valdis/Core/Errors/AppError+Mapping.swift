import Foundation

extension AppError {
    static func from(_ error: Error, context: AppErrorContext? = nil) -> AppError {
        if var appError = error as? AppError {
            if appError.context == nil {
                appError.context = context
            }
            return appError
        }

        let nsError = error as NSError
        let code = mapCode(from: nsError, context: context)
        return AppError(
            code: code,
            context: context,
            details: nil,
            underlying: AppErrorUnderlying(
                domain: nsError.domain,
                code: nsError.code,
                description: nsError.localizedDescription
            )
        )
    }

    private static func mapCode(from error: NSError, context: AppErrorContext?) -> AppErrorCode {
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
}
