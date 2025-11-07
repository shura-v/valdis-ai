import Foundation

final class BroadcastingTransportConnection: TransportConnection, @unchecked Sendable {
    let policy: SessionPolicy

    private let base: any TransportConnection
    private let eventBroadcaster: AsyncStreamBroadcaster<RealtimeSessionEvent>
    private let provisioningBroadcaster: AsyncStreamBroadcaster<ProvisionEvent>

    init(base: any TransportConnection) {
        self.base = base
        self.policy = base.policy
        self.eventBroadcaster = AsyncStreamBroadcaster(source: base.events())
        self.provisioningBroadcaster = AsyncStreamBroadcaster(source: base.provisioningEvents())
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

private final class AsyncStreamBroadcaster<Event: Sendable> {
    private let pumpTask: Task<Void, Never>?
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Event>.Continuation] = [:]

    init(source: AsyncStream<Event>) {
        pumpTask = Task { [weak self] in
            await self?.pump(source: source)
        }
    }

    deinit {
        pumpTask?.cancel()
    }

    func stream() -> AsyncStream<Event> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.remove(id)
            }
        }
    }

    private func remove(_ id: UUID) {
        lock.lock()
        let continuation = continuations.removeValue(forKey: id)
        lock.unlock()
        continuation?.finish()
    }

    private func pump(source: AsyncStream<Event>) async {
        for await value in source {
            lock.lock()
            let sinks = Array(continuations.values)
            lock.unlock()
            for continuation in sinks {
                continuation.yield(value)
            }
        }
        lock.lock()
        let sinks = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()
        for continuation in sinks {
            continuation.finish()
        }
    }
}
