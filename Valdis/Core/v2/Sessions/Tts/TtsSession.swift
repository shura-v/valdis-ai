import Foundation

actor TtsSession {
    private struct Subscriber {
        var continuation: AsyncStream<TtsSessionEvent>.Continuation
    }

    private enum TerminationOutcome {
        case completed
        case failed(ServerBackedErrorEvent)
    }

    private let descriptor: ProviderDescriptor
    private let capability: TtsCapability
    private let policy: SessionPolicy

    private var subscribers: [UUID: Subscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?

    init(
        descriptor: ProviderDescriptor,
        capability: TtsCapability,
        policy: SessionPolicy
    ) {
        self.descriptor = descriptor
        self.capability = capability
        self.policy = policy
        let sessionCapability = capability
        let task = Task<Void, Never> { [weak self, sessionCapability] in
            let stream = sessionCapability.events()
            guard let self else { return }
            await self.consume(stream: stream)
        }
        Task { [weak self] in
            await self?.setEventTask(task)
        }
    }

    deinit {
        eventTask?.cancel()
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        try await capability.listModels(request)
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        try await capability.startSynthesis(request)
    }

    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        try await capability.cancelSynthesis(cancellation)
    }

    func events() -> AsyncStream<TtsSessionEvent> {
        let identifier = UUID()
        return AsyncStream(
            TtsSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        ) { continuation in
            continuation.onTermination = { [weak self] _ in
                _ = Task<Void, Never> { [weak self, identifier] in
                    guard let self else { return }
                    await self.removeSubscriber(id: identifier)
                }
            }

            _ = Task<Void, Never> { [weak self, identifier] in
                guard let self else { return }
                await self.addSubscriber(id: identifier, continuation: continuation)
            }
        }
    }

    func teardown() async {
        let error = ServerBackedErrorEvent(
            message: "Session cancelled",
            details: [
                "providerKind": descriptor.kind.rawValue,
                "connectionType": descriptor.connectionType.rawValue
            ]
        )
        await finish(with: .failed(error), alreadyDeliveredError: false)
        eventTask?.cancel()
        eventTask = nil
    }
}

private extension TtsSession {
    private func setEventTask(_ task: Task<Void, Never>) {
        self.eventTask = task
    }
    func consume(stream: AsyncStream<TtsSessionEvent>) async {
        for await event in stream {
            await broadcast(event)
        }
        await finish(with: .completed, alreadyDeliveredError: false)
    }

    func broadcast(_ event: TtsSessionEvent) async {
        guard outcome == nil else { return }

        for id in subscribers.keys {
            subscribers[id]?.continuation.yield(event)
        }

        if case let .error(error) = event {
            await finish(with: .failed(error), alreadyDeliveredError: true)
        }
    }

    func addSubscriber(
        id: UUID,
        continuation: AsyncStream<TtsSessionEvent>.Continuation
    ) async {
        if let outcome {
            replayTermination(outcome, to: continuation)
            return
        }

        subscribers[id] = Subscriber(continuation: continuation)
    }

    func removeSubscriber(id: UUID) async {
        subscribers.removeValue(forKey: id)
    }

    private func finish(
        with outcome: TerminationOutcome,
        alreadyDeliveredError: Bool
    ) async {
        guard self.outcome == nil else { return }
        self.outcome = outcome

        let localSubscribers = subscribers
        subscribers.removeAll()

        switch outcome {
        case .completed:
            for subscriber in localSubscribers.values {
                subscriber.continuation.finish()
            }

        case let .failed(error):
            if !alreadyDeliveredError {
                for subscriber in localSubscribers.values {
                    subscriber.continuation.yield(.error(error))
                }
            }

            for subscriber in localSubscribers.values {
                subscriber.continuation.finish()
            }
        }
    }

    private func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<TtsSessionEvent>.Continuation
    ) {
        switch outcome {
        case .completed:
            continuation.finish()

        case let .failed(error):
            continuation.yield(.error(error))
            continuation.finish()
        }
    }
}
