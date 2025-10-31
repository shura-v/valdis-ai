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

    init(reason: String? = nil, willRetry: Bool) {
        self.reason = reason
        self.willRetry = willRetry
    }
}

struct RealtimeSessionFailure: Equatable, Sendable {
    var error: RealtimeErrorPayload

    init(error: RealtimeErrorPayload) {
        self.error = error
    }
}
