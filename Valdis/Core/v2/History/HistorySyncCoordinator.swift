import Foundation
import Logging

protocol TempMessagesRepository: Sendable {
    /// Tries to acknowledge a batch of temp messages at once.
    /// Returns the set of temp IDs that were successfully acknowledged.
    func acknowledge(temps: [TempMessageSnapshot]) async throws -> Set<UUID>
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


    private struct PendingMessage: Sendable {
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
    private var barrierWaiters: [CheckedContinuation<Void, Never>] = []
    private var snapshotTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var activeContinuation: AsyncStream<HistorySyncEvent>.Continuation?
    private var pendingPromotion: [PendingMessage] = []
    private var pendingAcknowledgement: [PendingMessage] = []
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
                await self.handleSnapshotEvent(.snapshotBatch(events))

                if events.isEmpty == false {
                    weakContinuation.yield(.snapshotBatch(events))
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
        // fast path 1: barrier was already released
        if hasReleasedBarrier {
            return
        }
        // fast path 2: barrier not even raised yet — nothing to wait for
        if isBarrierRaised == false {
            return
        }
        // slow path: snapshot/promoting is in progress → wait until finishSnapshotBarrier() resumes us
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            barrierWaiters.append(continuation)
        }
    }

    func performDurableOperation(
        _ operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        switch phase {
        case .idle, .live:
            try await operation()
        case .snapshot, .promoting:
            await waitForBarrierRelease()
            try await operation()
        }
    }
}

private extension HistorySyncCoordinator {

    private func finishSnapshotBarrier() async {
        guard hasReleasedBarrier == false else { return }
        guard phase == .snapshot || phase == .promoting else { return }
        hasReleasedBarrier = true
        phase = .promoting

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


    private func handleSnapshotEvent(_ event: HistorySyncEvent) async {
        switch event {
        case .snapshotBatch(let events):
            for nested in events {
                await handleSnapshotEvent(nested)
            }

        case .mutation(let mutation):
            guard case let .promoteMessage(temp, durable) = mutation else { return }

            let promotion = PendingMessage(temp: temp, durable: durable)
            enqueueAcknowledgement(promotion)

        case .cursorAdvanced, .completed, .failure:
            return
        }
    }

    private func handleLiveStreamEvent(_ event: HistorySyncEvent) async {
        switch event {
        case .snapshotBatch(let events):
            for nested in events {
                await handleLiveStreamEvent(nested)
            }

        case .mutation(let mutation):
            guard case let .promoteMessage(temp, durable) = mutation else { return }

            let acknowledgent = PendingMessage(temp: temp, durable: durable)
            enqueueAcknowledgement(acknowledgent)

            await flushPendingAcknowledgements()
            await processPendingPromotionsAfterBarrier()

        case .cursorAdvanced, .completed, .failure:
            return
        }
    }

    private var isBarrierRaised: Bool {
        switch phase {
        case .idle, .live:
            return false
        case .snapshot, .promoting:
            return true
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
        guard pendingAcknowledgement.isEmpty == false else { return }

        // 1. drain everything that's currently waiting for ACK
        var buffer: [PendingMessage] = []
        swap(&buffer, &pendingAcknowledgement)

        // 2. try to ACK the whole batch in one go
        let temps = buffer.map { $0.temp }
        let ackedIDs: Set<UUID>
        do {
            ackedIDs = try await tempMessagesRepository.acknowledge(temps: temps)
        } catch {
            // if the whole batch ACK failed, merge everything back and return — we'll retry later
            let merged = mergePromotions(drained: buffer, existing: pendingAcknowledgement)
            pendingAcknowledgement = merged
            logger.error(
                "Failed to batch-ack temp messages",
                metadata: ["error": "\(String(describing: error))"]
            )
            return
        }

        var unresolved: [PendingMessage] = []
        for candidate in buffer {
            if ackedIDs.contains(candidate.temp.id) {
                enqueuePromotion(candidate)
            } else {
                unresolved.append(candidate)
            }
        }

        if unresolved.isEmpty == false {
            // 3a. if at least one failed, merge them back with whatever arrived while we awaited
            let merged = mergePromotions(drained: unresolved, existing: pendingAcknowledgement)
            pendingAcknowledgement = merged
            // do NOT recurse here to avoid tight retry loop; scheduler will retry later
        } else {
            // 3b. all ACKs succeeded — there may be new ones that arrived while we awaited → drain again
            await flushPendingAcknowledgements()
        }
    }

    private func flushPendingPromotions() async {
        // 1. nothing to do
        guard pendingPromotion.isEmpty == false else { return }

        // 1. move everything out of pending into a local buffer
        var buffer: [PendingMessage] = []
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
        _ drainedPromotions: [PendingMessage]
    ) {
        guard drainedPromotions.isEmpty == false else { return }

        let mergedPromotions = mergePromotions(
            drained: drainedPromotions,
            existing: pendingPromotion
        )

        pendingPromotion = mergedPromotions
    }

    private func mergePromotions(
        drained: [PendingMessage],
        existing: [PendingMessage]
    ) -> [PendingMessage] {
        guard existing.isEmpty == false else { return drained }

        var merged: [PendingMessage] = []

        func upsert(_ message: PendingMessage) {
            if let index = merged.firstIndex(where: { $0.temp.id == message.temp.id }) {
                merged[index] = message
            } else {
                merged.append(message)
            }
        }

        for message in drained {
            upsert(message)
        }

        for message in existing {
            upsert(message)
        }

        return merged
    }

    private func enqueuePromotion(_ message: PendingMessage) {
        if let index = pendingPromotion.firstIndex(where: { $0.temp.id == message.temp.id }) {
            pendingPromotion[index] = message
            return
        }

        pendingPromotion.append(message)
    }

    private func enqueueAcknowledgement(_ message: PendingMessage) {
        if let index = pendingAcknowledgement.firstIndex(where: { $0.temp.id == message.temp.id }) {
            pendingAcknowledgement[index] = message
            return
        }

        pendingAcknowledgement.append(message)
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
    func acknowledge(temps: [TempMessageSnapshot]) async throws -> Set<UUID> { [] }
}

private struct MessagesRepositoryNoop: MessagesRepository {
    func promote(tempBatch: TempPromotionBatch) async throws {}
}
