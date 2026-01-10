import Foundation

/// Shared configuration for capability sessions so transports and lifecycle
/// coordinators follow the same buffering, retry, and reconnect rules.
struct SessionPolicy: Equatable, Sendable {
    struct RetryPolicy: Equatable, Sendable {
        var delay: Duration
        var maximumAttempts: Int?

        init(
            delay: Duration = .seconds(10),
            maximumAttempts: Int? = nil
        ) {
            self.delay = delay
            self.maximumAttempts = maximumAttempts
        }
    }

    var eventBufferLimit: Int
    /// Delay between reconnection attempts for long-lived WebSocket transports.
    /// The lifecycle layer applies a fixed cadence to minimise server pressure.
    var reconnectDelay: Duration
    var pingInterval: Duration?
    var missedPingLimit: Int
    var requestTimeout: Duration
    var retryPolicy: RetryPolicy
    var periodicProbeInterval: Duration?

    init(
        eventBufferLimit: Int = 128,
        reconnectDelay: Duration = .seconds(10),
        pingInterval: Duration? = .seconds(120),
        missedPingLimit: Int = 2,
        requestTimeout: Duration = .seconds(10),
        retryPolicy: RetryPolicy = RetryPolicy(),
        periodicProbeInterval: Duration? = .seconds(10)
    ) {
        self.eventBufferLimit = eventBufferLimit
        self.reconnectDelay = reconnectDelay
        self.pingInterval = pingInterval
        self.missedPingLimit = missedPingLimit
        self.requestTimeout = requestTimeout
        self.retryPolicy = retryPolicy
        self.periodicProbeInterval = periodicProbeInterval
    }
}
