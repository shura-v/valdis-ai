import Foundation

enum RealtimeSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(RealtimeSessionDisconnection)
    case message(RealtimeEventEnvelope)
    case failure(RealtimeSessionFailure)
}

struct RealtimeSessionDisconnection: Equatable, Sendable {
    var reason: String?
    var willRetry: Bool
    var appError: AppError?

    init(reason: String? = nil, willRetry: Bool, appError: AppError? = nil) {
        self.reason = reason
        self.willRetry = willRetry
        self.appError = appError
    }
}

struct RealtimeSessionFailure: Equatable, Sendable {
    var error: RealtimeErrorPayload
    var appError: AppError?

    init(error: RealtimeErrorPayload, appError: AppError? = nil) {
        self.error = error
        self.appError = appError
    }
}
