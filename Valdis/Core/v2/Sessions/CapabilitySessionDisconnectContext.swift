import Foundation

struct DisconnectContext: Sendable {
    var token: DisconnectHookToken
    var reason: SessionDisconnectReason
}

enum CapabilitySessionDisconnectContext {
    @TaskLocal static var current: DisconnectContext?
}
