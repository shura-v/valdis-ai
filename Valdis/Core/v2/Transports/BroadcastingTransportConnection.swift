import Foundation
import struct os.OSAllocatedUnfairLock

final class BroadcastingTransportConnection: TransportConnection, @unchecked Sendable {
    let policy: SessionPolicy

    private let base: any TransportConnection
    private let eventBroadcaster: AsyncStreamBroadcaster<RealtimeSessionEvent>
    private let provisioningBroadcaster: AsyncStreamBroadcaster<ProvisionEvent>

    init(base: any TransportConnection) {
        self.base = base
        self.policy = base.policy
        self.eventBroadcaster = AsyncStreamBroadcaster(source: base.events(), replayLatest: true)
        self.provisioningBroadcaster = AsyncStreamBroadcaster(source: base.provisioningEvents(), replayLatest: true)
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

final class AsyncStreamBroadcaster<Event: Sendable>: Sendable {
    private struct State: Sendable {
        var continuations: [UUID: AsyncStream<Event>.Continuation] = [:]
        var lastValue: Event?
        var isFinished = false
        var pumpTask: Task<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let replayLatest: Bool

    init(source: AsyncStream<Event>, replayLatest: Bool = false) {
        self.replayLatest = replayLatest
        let task = Task { [weak self] in
            for await value in source {
                guard let self else { return }
                self.broadcast(value)
            }
            self?.finishAll()
        }
        state.withLock { $0.pumpTask = task }
    }

    deinit {
        let task = state.withLock { state -> Task<Void, Never>? in
            let current = state.pumpTask
            state.pumpTask = nil
            return current
        }
        task?.cancel()
    }

    func stream() -> AsyncStream<Event> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                self?.remove(id)
            }
            let alreadyFinished: Bool = state.withLock { state in
                if state.isFinished {
                    return true
                }
                if replayLatest, let lastValue = state.lastValue {
                    _ = continuation.yield(lastValue)
                }
                state.continuations[id] = continuation
                return false
            }
            if alreadyFinished {
                continuation.finish()
            }
        }
    }

    private func remove(_ id: UUID) {
        state.withLock {
            _ = $0.continuations.removeValue(forKey: id)
        }
    }

    private func broadcast(_ value: Event) {
        let sinks = state.withLock { state -> [AsyncStream<Event>.Continuation] in
            guard state.isFinished == false else { return [] }
            if replayLatest {
                state.lastValue = value
            }
            return Array(state.continuations.values)
        }
        for continuation in sinks {
            continuation.yield(value)
        }
    }

    private func finishAll() {
        let sinks = state.withLock { state -> [AsyncStream<Event>.Continuation] in
            state.isFinished = true
            state.lastValue = nil
            let values = Array(state.continuations.values)
            state.continuations.removeAll()
            return values
        }
        for continuation in sinks {
            continuation.finish()
        }
    }

    func finish() async {
        let task = state.withLock { state -> Task<Void, Never>? in
            let current = state.pumpTask
            state.pumpTask = nil
            return current
        }
        task?.cancel()
        finishAll()
    }
}
