import Foundation

/// Unified surface consumed by session actors regardless of the underlying transport strategy.
///
/// Implementations honour the timing and buffering guarantees described in
/// `docs/session-migration-plan.md` Phase 3 §5. The policy exposes shared
/// defaults so reconnect cadence, heartbeat behaviour, and retry strategies stay
/// aligned across WebSocket, REST, and local executors.
protocol TransportConnection: Sendable {
    var policy: SessionPolicy { get }

    func send(_ command: TransportCommand) async throws
    func events() -> AsyncStream<RealtimeSessionEvent>
    func provisioningEvents() -> AsyncStream<ProvisionEvent>
    func cancel(id: TransportCancellation)
    func shutdown() async
}

protocol WebSocketConnection: TransportConnection {}

protocol RestConnection: TransportConnection {
    func execute(_ command: RestCommand) async throws -> RealtimeSessionEvent?
}

protocol LocalExecutor: TransportConnection {}
