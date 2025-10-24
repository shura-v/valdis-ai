import Foundation

actor ServerBackedHistoryProvider: HistoryProvider {
    private struct Subscriber {
        var continuation: AsyncStream<HistorySyncEvent>.Continuation
    }

    private enum TerminationOutcome {
        case completed
        case failed(HistorySyncError)
    }

    private let workflowStorage: WorkflowStorageClient
    private let makeSessionEvents: @Sendable () -> AsyncStream<ServerBackedSessionEvent>

    private var subscribers: [UUID: Subscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?

    init(
        workflowStorage: WorkflowStorageClient,
        sessionEvents: @escaping @Sendable () -> AsyncStream<ServerBackedSessionEvent>
    ) {
        self.workflowStorage = workflowStorage
        makeSessionEvents = sessionEvents
    }

    deinit {
        eventTask?.cancel()
    }

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        _ = cursor
        try Task.checkCancellation()
        _ = workflowStorage
        return []
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: HistorySyncEvent.self,
            bufferingPolicy: .bufferingOldest(HistoryProviderConfiguration.eventBufferLimit)
        )

        continuation.onTermination = { [weak self] _ in
            _ = Task<Void, Never> { [weak self, identifier] in
                guard let self else { return }
                await self.removeSubscriber(id: identifier)
            }
        }

        addSubscriber(id: identifier, continuation: continuation)
        startEventsIfNeeded()
        return stream
    }
}

private extension ServerBackedHistoryProvider {
    func startEventsIfNeeded() {
        guard eventTask == nil else { return }
        let sessionEvents = makeSessionEvents
        let task = Task<Void, Never> { [weak self] in
            let stream = sessionEvents()
            guard let self else { return }
            await self.consume(stream: stream)
        }
        eventTask = task
    }

    func consume(stream: AsyncStream<ServerBackedSessionEvent>) async {
        for await sessionEvent in stream {
            let mapped = await map(sessionEvent: sessionEvent)
            await broadcast(mapped)
        }
        await finish(with: .completed)
    }

    func broadcast(_ events: [HistorySyncEvent]) async {
        guard outcome == nil else { return }
        guard events.isEmpty == false else { return }

        let identifiers = subscribers.keys
        for id in identifiers {
            guard let continuation = subscribers[id]?.continuation else { continue }
            for event in events {
                continuation.yield(event)
                if case let .failure(error) = event {
                    await finish(with: .failed(error), alreadyDeliveredError: true)
                    break
                }
            }
        }
    }

    func addSubscriber(id: UUID, continuation: AsyncStream<HistorySyncEvent>.Continuation) {
        if let outcome {
            replayTermination(outcome, to: continuation)
            return
        }

        subscribers[id] = Subscriber(continuation: continuation)
    }

    func removeSubscriber(id: UUID) async {
        subscribers.removeValue(forKey: id)
    }

    func finish(with outcome: TerminationOutcome, alreadyDeliveredError: Bool = false) async {
        guard self.outcome == nil else { return }
        self.outcome = outcome

        let localSubscribers = subscribers
        subscribers.removeAll()

        for subscriber in localSubscribers.values {
            switch outcome {
            case .completed:
                subscriber.continuation.finish()
            case let .failed(error):
                if alreadyDeliveredError == false {
                    subscriber.continuation.yield(.failure(error))
                }
                subscriber.continuation.finish()
            }
        }

        eventTask?.cancel()
        eventTask = nil
    }

    func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<HistorySyncEvent>.Continuation
    ) {
        switch outcome {
        case .completed:
            continuation.finish()
        case let .failed(error):
            continuation.yield(.failure(error))
            continuation.finish()
        }
    }

    func map(sessionEvent: ServerBackedSessionEvent) async -> [HistorySyncEvent] {
        switch sessionEvent {
        case .connected:
            return []

        case let .disconnected(disconnection):
            let message = disconnection.reason ?? "Session disconnected"
            let error = HistorySyncError(
                message: message,
                details: ["willRetry": String(disconnection.willRetry)]
            )
            return disconnection.willRetry ? [] : [.failure(error)]

        case let .failure(failure):
            let error = HistorySyncError(
                message: failure.error.message,
                details: failure.error.details
            )
            return [.failure(error)]

        case let .message(message):
            return await map(serverEvent: message)
        }
    }

    func map(serverEvent: ServerBackedEvent) async -> [HistorySyncEvent] {
        switch serverEvent {
        case let .error(errorEvent):
            let error = HistorySyncError(
                message: errorEvent.message,
                details: errorEvent.details
            )
            return [.failure(error)]

        case .providerModelListResponse:
            return []

        case .llm:
            return []

        case .unknown:
            return []
        }
    }
}
