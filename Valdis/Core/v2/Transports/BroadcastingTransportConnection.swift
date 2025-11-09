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

    func shutdown() async {
        await base.shutdown()
        await eventBroadcaster.finish()
        await provisioningBroadcaster.finish()
    }
}

actor AsyncStreamBroadcaster<Event: Sendable> {
    private var continuations: [UUID: AsyncStream<Event>.Continuation] = [:]
    private var pumpTask: Task<Void, Never>?

    init(source: AsyncStream<Event>) {
        Task { await self.startPump(source: source) }
    }

    deinit {
        pumpTask?.cancel()
    }

    nonisolated func stream() -> AsyncStream<Event> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.add(continuation, id: id) }
            continuation.onTermination = { _ in
                Task { await self.remove(id) }
            }
        }
    }

    private func add(
        _ continuation: AsyncStream<Event>.Continuation,
        id: UUID
    ) {
        continuations[id] = continuation
    }

    private func remove(_ id: UUID) {
        let continuation = continuations.removeValue(forKey: id)
        continuation?.finish()
    }

    private func broadcast(_ value: Event) {
        for continuation in continuations.values {
            continuation.yield(value)
        }
    }

    private func finishAll() {
        let sinks = continuations.values
        continuations.removeAll()
        sinks.forEach { $0.finish() }
    }

    func finish() async {
        pumpTask?.cancel()
        await finishAll()
    }

    private func startPump(source: AsyncStream<Event>) async {
        pumpTask = Task { [weak self] in
            guard let self else { return }
            for await value in source {
                await self.broadcast(value)
            }
            await self.finishAll()
        }
    }
}
