import Foundation

enum SttSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case error(ServerBackedErrorEvent)
}
