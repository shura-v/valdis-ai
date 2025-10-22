import Foundation

public enum ServerBackedSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case message(ServerBackedEvent)
    case failure(ServerBackedSessionFailure)
}

public struct ServerBackedSessionDisconnection: Equatable, Sendable {
    public var reason: String?
    public var willRetry: Bool

    public init(reason: String? = nil, willRetry: Bool) {
        self.reason = reason
        self.willRetry = willRetry
    }
}

public struct ServerBackedSessionFailure: Equatable, Sendable {
    public var error: ServerBackedErrorEvent

    public init(error: ServerBackedErrorEvent) {
        self.error = error
    }
}
