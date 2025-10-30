import Foundation
import Logging

protocol TempMessagesRepository: Sendable {
    func acknowledge(temp: TempMessageSnapshot) async throws -> Bool
}

protocol MessagesRepository: Sendable {
    func promote(tempBatch: TempPromotionBatch) async throws
}

struct TempPromotionRecord: Equatable, Sendable {
    var temp: TempMessageSnapshot
    var durable: MessageSnapshot
}

struct TempPromotionBatch: Equatable, Sendable {
    var id: UUID
    var snapshotCompletedAt: Date
    var records: [TempPromotionRecord]
}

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

    private struct PendingPromotion: Sendable {
        var temp: TempMessageSnapshot
        var durable: MessageSnapshot
    }

    private let logger: Logger
    private let metrics: Metrics
    private let tempMessagesRepository: TempMessagesRepository
    private let messagesRepository: MessagesRepository
    private let now: @Sendable () -> Date

    private var phase: Phase = .idle
    private var hasReleasedBarrier = false
    private var pendingDurableRequests: [DurableRequest] = []
    private var barrierWaiters: [CheckedContinuation<Void, Never>] = []
    private var snapshotTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var activeContinuation: AsyncStream<HistorySyncEvent>.Continuation?
    private var pendingPromotion: [PendingPromotion] = []
    private var pendingAcknowledgement: [PendingPromotion] = []
    private var pendingPromotionRetryTask: Task<Void, Never>?
    private var lastSnapshotCompletionDate: Date

    init(
        logger: Logger = Logger(label: "HistorySyncCoordinator"),
        metrics: Metrics = Metrics(),
        tempMessagesRepository: TempMessagesRepository = TempMessagesRepositoryNoop(),
        messagesRepository: MessagesRepository = MessagesRepositoryNoop(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.logger = logger
        self.metrics = metrics
        self.tempMessagesRepository = tempMessagesRepository
        self.messagesRepository = messagesRepository
        self.now = now
        lastSnapshotCompletionDate = now()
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

        snapshotTask = Task { [weak self, weakContinuation = continuation] in
            guard let self else {
                return
            }

            do {
                let events = try await loadSnapshot()
                for event in events {
                    await self.handleSnapshotEvent(event)
                    weakContinuation.yield(event)
                }
            } catch {
                let errorDescription = String(describing: error)
                let snapshotError = HistorySyncError(
                    message: "Snapshot load failed",
                    details: ["error": errorDescription]
                )
                weakContinuation.yield(.failure(snapshotError))

                await self.handleSnapshotFailureAfterSnapshotError(errorDescription: errorDescription)
                return
            }

            await finishSnapshotBarrier()
        }

        let liveStream = await subscribe()

        liveTask = Task { [weak self, weakContinuation = continuation, liveStream] in
            var iterator = liveStream.makeAsyncIterator()
            while let event = await iterator.next() {
                await self?.handleLiveStreamEvent(event)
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
        resetPendingState()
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
        lastSnapshotCompletionDate = now()
        await processPendingPromotionsAfterBarrier()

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

    private func handleSnapshotEvent(_ event: HistorySyncEvent) async {
        guard case let .mutation(mutation) = event else { return }
        guard case let .promoteMessage(temp, durable) = mutation else { return }

        let promotion = PendingPromotion(temp: temp, durable: durable)
        if isBarrierRaised {
            enqueuePromotion(promotion)
            return
        }

        if await acknowledge(promotion) {
            enqueuePromotion(promotion)
        } else {
            enqueueAcknowledgement(promotion)
        }
    }

    private func handleLiveStreamEvent(_ event: HistorySyncEvent) async {
        guard case let .mutation(mutation) = event else { return }
        guard case let .promoteMessage(temp, durable) = mutation else { return }

        let promotion = PendingPromotion(temp: temp, durable: durable)

        await recordLivePromotion(promotion)
        await processPendingPromotionsAfterBarrier()
    }

    private var isBarrierRaised: Bool {
        switch phase {
        case .idle, .live:
            return false
        case .snapshot, .promoting:
            return true
        }
    }

    private func recordLivePromotion(_ promotion: PendingPromotion) async {
        let didAcknowledge = await acknowledge(promotion)

        if isBarrierRaised {
            if didAcknowledge {
                enqueuePromotion(promotion)
            } else {
                enqueueAcknowledgement(promotion)
            }
            return
        }

        if didAcknowledge {
            enqueuePromotion(promotion)
        } else {
            enqueueAcknowledgement(promotion)
        }
    }

    private func acknowledge(_ promotion: PendingPromotion) async -> Bool {
        do {
            let didAcknowledge = try await tempMessagesRepository.acknowledge(temp: promotion.temp)
            if didAcknowledge == false {
                logger.debug(
                    "ack_missing_temp",
                    metadata: ["id": "\(promotion.temp.id.uuidString)"]
                )
            }
            return didAcknowledge
        } catch {
            logger.error(
                "Failed to acknowledge temp message",
                metadata: [
                    "id": "\(promotion.temp.id.uuidString)",
                    "error": "\(String(describing: error))"
                ]
            )
            return false
        }
    }

    private func processPendingPromotionsAfterBarrier() async {
        guard isBarrierRaised == false else { return }

        await flushPendingAcknowledgements()
        await flushPendingPromotions()

        if pendingAcknowledgement.isEmpty && pendingPromotion.isEmpty {
            pendingPromotionRetryTask?.cancel()
            pendingPromotionRetryTask = nil
        } else {
            schedulePendingPromotionRetry()
        }
    }

    private func flushPendingAcknowledgements() async {
        guard isBarrierRaised == false else { return }
        guard pendingAcknowledgement.isEmpty == false else { return }

        // Drain current acknowledgements into a local buffer
        var buffer: [PendingPromotion] = []
        swap(&buffer, &pendingAcknowledgement)
        var unresolved: [PendingPromotion] = []

        for candidate in buffer {
            if await acknowledge(candidate) {
                // successfully ACKed → move to promotion queue
                enqueuePromotion(candidate)
            } else {
                unresolved.append(candidate)
            }
        }

        if unresolved.isEmpty == false {
            // merge back with anything that may have arrived while we were awaiting
            let merged = mergePromotions(drained: unresolved, existing: pendingAcknowledgement)
            pendingAcknowledgement = merged
        }
    }

    private func flushPendingPromotions() async {
        // 1. nothing to do
        guard pendingPromotion.isEmpty == false else { return }

        // 1. move everything out of pending into a local buffer
        var buffer: [PendingPromotion] = []
        swap(&buffer, &pendingPromotion)

        // 2. build one DB batch from the buffer
        let batch = TempPromotionBatch(
            id: UUID(),
            snapshotCompletedAt: lastSnapshotCompletionDate,
            records: buffer.map { TempPromotionRecord(temp: $0.temp, durable: $0.durable) }
        )

        do {
            // 2. single transaction in the repository
            try await messagesRepository.promote(tempBatch: batch)
            // 4. after successful flush, run again in case new promotions arrived during await
            await flushPendingPromotions()
        } catch {
            // 3. if DB write failed, put everything back, but merge with whatever arrived while we awaited
            let merged = mergePromotions(drained: buffer, existing: pendingPromotion)
            pendingPromotion = merged

            logger.error(
                "Failed to promote pending temp messages",
                metadata: ["error": "\(String(describing: error))"]
            )
        }
    }

    private func restoreDrainedPromotions(
        _ drainedPromotions: [PendingPromotion]
    ) {
        guard drainedPromotions.isEmpty == false else { return }

        let mergedPromotions = mergePromotions(
            drained: drainedPromotions,
            existing: pendingPromotion
        )

        pendingPromotion = mergedPromotions
    }

    private func mergePromotions(
        drained: [PendingPromotion],
        existing: [PendingPromotion]
    ) -> [PendingPromotion] {
        guard existing.isEmpty == false else { return drained }

        var merged: [PendingPromotion] = []

        func upsert(_ promotion: PendingPromotion) {
            if let index = merged.firstIndex(where: { $0.temp.id == promotion.temp.id }) {
                merged[index] = promotion
            } else {
                merged.append(promotion)
            }
        }

        for promotion in drained {
            upsert(promotion)
        }

        for promotion in existing {
            upsert(promotion)
        }

        return merged
    }

    private func enqueuePromotion(_ promotion: PendingPromotion) {
        if let index = pendingPromotion.firstIndex(where: { $0.temp.id == promotion.temp.id }) {
            pendingPromotion[index] = promotion
            return
        }

        pendingPromotion.append(promotion)
    }

    private func enqueueAcknowledgement(_ promotion: PendingPromotion) {
        if let index = pendingAcknowledgement.firstIndex(where: { $0.temp.id == promotion.temp.id }) {
            pendingAcknowledgement[index] = promotion
            return
        }

        pendingAcknowledgement.append(promotion)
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
        resetPendingState()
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

        resetPendingState()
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

    private func resetPendingState() {
        pendingPromotionRetryTask?.cancel()
        pendingPromotionRetryTask = nil
        pendingPromotion.removeAll(keepingCapacity: true)
        pendingAcknowledgement.removeAll(keepingCapacity: true)
    }

    private func schedulePendingPromotionRetry() {
        guard pendingPromotionRetryTask == nil else { return }
        guard pendingAcknowledgement.isEmpty == false || pendingPromotion.isEmpty == false else { return }

        pendingPromotionRetryTask = Task<Void, Never> { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }

            await self?.performPendingPromotionRetry()
        }
    }

    private func performPendingPromotionRetry() async {
        pendingPromotionRetryTask = nil
        await processPendingPromotionsAfterBarrier()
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

private struct TempMessagesRepositoryNoop: TempMessagesRepository {
    func acknowledge(temp: TempMessageSnapshot) async throws -> Bool { false }
}

private struct MessagesRepositoryNoop: MessagesRepository {
    func promote(tempBatch: TempPromotionBatch) async throws {}
}
