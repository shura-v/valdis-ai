import Foundation

enum ServerBackedSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case message(ServerBackedEvent)
    case failure(ServerBackedSessionFailure)
}

struct ServerBackedSessionDisconnection: Equatable, Sendable {
    var reason: String?
    var willRetry: Bool

    init(reason: String? = nil, willRetry: Bool) {
        self.reason = reason
        self.willRetry = willRetry
    }
}

struct ServerBackedSessionFailure: Equatable, Sendable {
    var error: ServerBackedErrorEvent

    init(error: ServerBackedErrorEvent) {
        self.error = error
    }
}
