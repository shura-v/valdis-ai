import Foundation

enum AppErrorContext: String, Sendable {
    case setupConnection
    case realtimeWebSocket
    case historySync
}
