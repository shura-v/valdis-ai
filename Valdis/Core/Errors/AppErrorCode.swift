import Foundation

enum AppErrorCode: Equatable, Sendable {
    case network(Network)
    case realtime(Realtime)
    case auth(Auth)
    case provider(Provider)
    case unknown

    enum Network: String, Sendable {
        case unreachable
        case timedOut
        case connectionLost
        case tlsFailure
    }

    enum Realtime: String, Sendable {
        case socketNotConnected
        case handshakeBadResponse
        case connectionRefused
    }

    enum Auth: String, Sendable {
        case unauthorized
    }

    enum Provider: String, Sendable {
        case misconfigured
    }
}

extension AppErrorCode {
    var stableCode: String {
        switch self {
        case .network(let code):
            return "network.\(code.rawValue)"
        case .realtime(let code):
            return "realtime.\(code.rawValue)"
        case .auth(let code):
            return "auth.\(code.rawValue)"
        case .provider(let code):
            return "provider.\(code.rawValue)"
        case .unknown:
            return "unknown"
        }
    }

    var summary: String {
        switch self {
        case .network(.unreachable):
            return "Can't reach the server."
        case .network(.timedOut):
            return "The request timed out."
        case .network(.connectionLost):
            return "Connection was lost."
        case .network(.tlsFailure):
            return "Secure connection failed."
        case .realtime(.socketNotConnected):
            return "Can't connect to the server."
        case .realtime(.handshakeBadResponse):
            return "Received an invalid response."
        case .realtime(.connectionRefused):
            return "Server refused the connection."
        case .auth(.unauthorized):
            return "You're not authorized."
        case .provider(.misconfigured):
            return "Provider configuration is invalid."
        case .unknown:
            return "Something went wrong."
        }
    }

    var recovery: String? {
        switch self {
        case .network:
            return "Check your connection and try again."
        case .realtime:
            return "Make sure your Mac is online and Valdis is running, then retry."
        case .auth:
            return "Check your credentials and try again."
        case .provider:
            return "Review your provider settings and try again."
        case .unknown:
            return nil
        }
    }
}
