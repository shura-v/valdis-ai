import Foundation

struct SessionPolicy: Equatable, Sendable {
    var eventBufferLimit: Int
    var commandTimeout: Duration
    var reconnectBackoff: Duration
    var keepAliveInterval: Duration?

    init(
        eventBufferLimit: Int = 64,
        commandTimeout: Duration = .seconds(30),
        reconnectBackoff: Duration = .seconds(5),
        keepAliveInterval: Duration? = .seconds(30)
    ) {
        self.eventBufferLimit = eventBufferLimit
        self.commandTimeout = commandTimeout
        self.reconnectBackoff = reconnectBackoff
        self.keepAliveInterval = keepAliveInterval
    }
}
