import Foundation
import Logging

actor HistorySyncCoordinator {
    enum Phase: Equatable, Sendable {
        case idle
        case snapshot
        case promoting
        case live
    }

    struct Metrics: Sendable {
        var recordBarrierRaised: @Sendable () -> Void
        var recordBarrierReleased: @Sendable () -> Void

        init(
            recordBarrierRaised: @escaping @Sendable () -> Void = {},
            recordBarrierReleased: @escaping @Sendable () -> Void = {}
        ) {
            self.recordBarrierRaised = recordBarrierRaised
            self.recordBarrierReleased = recordBarrierReleased
        }
    }

    private struct DurableRequest {
        var id: UUID
        var operation: @Sendable () async throws -> Void
        var continuation: CheckedContinuation<Void, Error>
    }

    private let logger: Logger
    private let metrics: Metrics

    private var phase: Phase = .idle
    private var hasReleasedBarrier = false
    private var pendingDurableRequests: [DurableRequest] = []
    private var barrierWaiters: [CheckedContinuation<Void, Never>] = []
    private var snapshotTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var activeContinuation: AsyncStream<HistorySyncEvent>.Continuation?

    init(
        logger: Logger = Logger(label: "HistorySyncCoordinator"),
        metrics: Metrics = Metrics()
    ) {
        self.logger = logger
        self.metrics = metrics
    }

    func start(
        loadSnapshot: @escaping @Sendable () async throws -> [HistorySyncEvent],
        subscribe: @escaping @Sendable () async -> AsyncStream<HistorySyncEvent>
    ) async -> AsyncStream<HistorySyncEvent> {
        guard phase == .idle else {
            return makeCompletedStream()
        }

        phase = .snapshot
        hasReleasedBarrier = false
        metrics.recordBarrierRaised()
        logger.info("History snapshot started; barrier raised")

        let (stream, continuation) = AsyncStream.makeStream(
            of: HistorySyncEvent.self,
            bufferingPolicy: .unbounded
        )
        activeContinuation = continuation

        snapshotTask = Task { [weakContinuation = continuation] in
            do {
                let events = try await loadSnapshot()
                for event in events {
                    weakContinuation.yield(event)
                }
            } catch {
                let errorDescription = String(describing: error)
                let snapshotError = HistorySyncError(
                    message: "Snapshot load failed",
                    details: ["error": errorDescription]
                )
                weakContinuation.yield(.failure(snapshotError))

                await handleSnapshotFailureAfterSnapshotError(errorDescription: errorDescription)
                return
            }

            await finishSnapshotBarrier()
        }

        liveTask = Task { [weakContinuation = continuation] in
            let liveStream = await subscribe()
            var iterator = liveStream.makeAsyncIterator()
            while let event = await iterator.next() {
                weakContinuation.yield(event)
            }
            weakContinuation.finish()
        }

        continuation.onTermination = { @Sendable _ in
            Task<Void, Never> { @Sendable () async -> Void in
                await self.handleStreamTermination()
            }
        }

        return stream
    }

    func stop() async {
        await cancelActiveTasks()
        await failPendingRequestsWithCancellation()
        phase = .idle
        hasReleasedBarrier = false
    }

    func currentPhase() -> Phase {
        phase
    }

    func waitForBarrierRelease() async {
        switch phase {
        case .idle, .live:
            return
        case .snapshot, .promoting:
            await withCheckedContinuation { continuation in
                barrierWaiters.append(continuation)
            }
        }
    }

    func performDurableOperation(
        _ operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        switch phase {
        case .idle:
            try await operation()

        case .live where hasReleasedBarrier:
            try await operation()

        case .live:
            try await operation()

        case .snapshot, .promoting:
            let requestID = UUID()
            try await withTaskCancellationHandler(
                operation: { @Sendable () async throws -> Void in
                    try await self.enqueueDurableRequest(
                        id: requestID,
                        operation: operation
                    )
                },
                onCancel: { @Sendable in
                    Task<Void, Never> { @Sendable () async -> Void in
                        await self.cancelDurableRequest(id: requestID)
                    }
                }
            )
        }
    }
}

private extension HistorySyncCoordinator {
    private func enqueueDurableRequest(
        id: UUID,
        operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let request = DurableRequest(
                id: id,
                operation: operation,
                continuation: continuation
            )
            pendingDurableRequests.append(request)
        }
    }

    private func finishSnapshotBarrier() async {
        guard hasReleasedBarrier == false else { return }
        guard phase == .snapshot || phase == .promoting else { return }
        hasReleasedBarrier = true
        phase = .promoting

        await drainPendingRequests()
        phase = .live

        let waiters = barrierWaiters
        barrierWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters {
            waiter.resume()
        }

        metrics.recordBarrierReleased()
        logger.info("History snapshot barrier released")
    }

    private func drainPendingRequests() async {
        while pendingDurableRequests.isEmpty == false {
            let requests = pendingDurableRequests
            pendingDurableRequests.removeAll(keepingCapacity: true)

            for request in requests {
                await execute(request)
            }
        }
    }

    private func execute(_ request: DurableRequest) async {
        do {
            try await request.operation()
            request.continuation.resume(returning: ())
        } catch {
            request.continuation.resume(throwing: error)
        }
    }

    private func cancelDurableRequest(id: UUID) async {
        guard let index = pendingDurableRequests.firstIndex(where: { $0.id == id }) else {
            return
        }

        let request = pendingDurableRequests.remove(at: index)
        request.continuation.resume(throwing: CancellationError())
    }

    private func handleSnapshotFailureAfterSnapshotError(errorDescription: String) async {
        logger.error(
            "History snapshot failed; cancelling pending work",
            metadata: ["error": "\(errorDescription)"]
        )

        let liveTask = liveTask
        self.liveTask = nil
        liveTask?.cancel()

        let continuation = activeContinuation
        activeContinuation = nil
        continuation?.finish()

        await failPendingRequestsWithCancellation()

        snapshotTask = nil
        phase = .idle
        hasReleasedBarrier = false
    }

    private func handleStreamTermination() async {
        let shouldForceCancel = phase != .idle && hasReleasedBarrier == false

        if shouldForceCancel {
            await cancelActiveTasks()
            await failPendingRequestsWithCancellation()

            metrics.recordBarrierReleased()
            logger.info("History snapshot barrier cancelled during stream termination")
        } else {
            await finishActiveTasksPreservingSnapshot()
        }

        phase = .idle
        hasReleasedBarrier = false
    }

    private func finishActiveTasksPreservingSnapshot() async {
        let liveTask = liveTask
        self.liveTask = nil
        liveTask?.cancel()

        let continuation = activeContinuation
        activeContinuation = nil
        continuation?.finish()

        let snapshotTask = snapshotTask
        self.snapshotTask = nil
        await snapshotTask?.value
    }

    private func cancelActiveTasks() async {
        let snapshotTask = snapshotTask
        self.snapshotTask = nil
        snapshotTask?.cancel()
        let liveTask = liveTask
        self.liveTask = nil
        liveTask?.cancel()
        activeContinuation?.finish()
        activeContinuation = nil
    }

    private func failPendingRequestsWithCancellation() async {
        let requests = pendingDurableRequests
        pendingDurableRequests.removeAll(keepingCapacity: true)
        for request in requests {
            request.continuation.resume(throwing: CancellationError())
        }

        let waiters = barrierWaiters
        barrierWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters {
            waiter.resume()
        }
    }

    func makeCompletedStream() -> AsyncStream<HistorySyncEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

extension HistorySyncCoordinator.Metrics {
    static let noop = HistorySyncCoordinator.Metrics()
}
