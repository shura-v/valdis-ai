import Foundation

/// Shared configuration for capability sessions so transports and lifecycle
/// coordinators follow the same buffering, retry, and reconnect rules.
struct SessionPolicy: Equatable, Sendable {
    struct RetryPolicy: Equatable, Sendable {
        var step: Duration
        var maximumDelay: Duration
        var maximumAttempts: Int

        init(
            step: Duration = .milliseconds(200),
            maximumDelay: Duration = .seconds(2),
            maximumAttempts: Int = 5
        ) {
            self.step = step
            self.maximumDelay = maximumDelay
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
        reconnectDelay: Duration = .seconds(1),
        pingInterval: Duration? = .seconds(30),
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
