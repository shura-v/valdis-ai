import Foundation

enum TtsSessionEvent: Equatable, Sendable {
    case connected
    case disconnected(ServerBackedSessionDisconnection)
    case error(ServerBackedErrorEvent)
}
