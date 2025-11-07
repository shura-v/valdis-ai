import Foundation

/// Transport wrapper that fans out session and provisioning events so multiple
/// consumers can observe the same underlying connection without interfering
/// with each other.
actor BroadcastingTransportConnection: TransportConnection {
    nonisolated let policy: SessionPolicy

    private let base: any TransportConnection
    private let eventBroadcaster: TransportEventBroadcaster<RealtimeSessionEvent>
    private let provisioningBroadcaster: TransportEventBroadcaster<ProvisionEvent>

    init(base: any TransportConnection) {
        self.base = base
        self.policy = base.policy
        eventBroadcaster = TransportEventBroadcaster(source: base.events())
        provisioningBroadcaster = TransportEventBroadcaster(source: base.provisioningEvents())
    }

    func send(_ command: TransportCommand) async throws {
        try await base.send(command)
    }

    func events() -> AsyncStream<RealtimeSessionEvent> {
        eventBroadcaster.stream()
    }

    func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        provisioningBroadcaster.stream()
    }

    func cancel(id: TransportCancellation) {
        base.cancel(id: id)
    }
}

private actor TransportEventBroadcaster<Event: Sendable> {
    private let source: AsyncStream<Event>
    private var continuations: [UUID: AsyncStream<Event>.Continuation] = [:]
    private var pumpTask: Task<Void, Never>?

    init(source: AsyncStream<Event>) {
        self.source = source
        self.pumpTask = Task { await self.pump() }
    }

    deinit {
        pumpTask?.cancel()
    }

    func stream() -> AsyncStream<Event> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.remove(id) }
            }
        }
    }

    private func pump() async {
        for await value in source {
            for continuation in continuations.values {
                continuation.yield(value)
            }
        }
        finishAll()
    }

    private func remove(_ id: UUID) {
        continuations.removeValue(forKey: id)?.finish()
    }

    private func finishAll() {
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }
}
