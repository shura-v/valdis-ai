import Foundation

/// Shared configuration for capability sessions so transports and lifecycle
/// coordinators follow the same buffering, retry, and reconnect rules.
struct SessionPolicy: Equatable, Sendable {
    struct RetryPolicy: Equatable, Sendable {
        var delay: Duration
        var maximumAttempts: Int?

        init(
            delay: Duration = .seconds(3),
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
    var requestTimeout: Duration
    var retryPolicy: RetryPolicy
    var periodicProbeInterval: Duration?

    init(
        eventBufferLimit: Int = 128,
        reconnectDelay: Duration = .seconds(2),
        requestTimeout: Duration = .seconds(15),
        retryPolicy: RetryPolicy = RetryPolicy(),
        periodicProbeInterval: Duration? = .seconds(20)
    ) {
        self.eventBufferLimit = eventBufferLimit
        self.reconnectDelay = reconnectDelay
        self.requestTimeout = requestTimeout
        self.retryPolicy = retryPolicy
        self.periodicProbeInterval = periodicProbeInterval
    }
}
