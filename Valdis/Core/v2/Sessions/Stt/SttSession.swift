import Foundation

actor SttSession {
    private struct Subscriber {
        var continuation: AsyncStream<SttSessionEvent>.Continuation
    }

    private enum TerminationOutcome {
        case completed
        case failed(RealtimeErrorPayload)
    }

    private let snapshot: ProviderSnapshot
    private let capability: SttCapability
    private let policy: SessionPolicy

    private var subscribers: [UUID: Subscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?
    private var activeTranscriptions: Set<UUID> = []

    init(
        snapshot: ProviderSnapshot,
        capability: SttCapability,
        policy: SessionPolicy
    ) {
        self.snapshot = snapshot
        self.capability = capability
        self.policy = policy
    }

    deinit {
        eventTask?.cancel()
    }

    func modelProvisioning() -> ModelProvisioning? {
        capability.modelProvisioning
    }

    func listModels(_ request: SttModelListRequest) async throws {
        try Task.checkCancellation()
        try await capability.listModels(request)
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try Task.checkCancellation()
        activeTranscriptions.insert(request.transcriptionID)
        do {
            try await capability.startTranscribe(request)
        } catch {
            activeTranscriptions.remove(request.transcriptionID)
            throw error
        }
    }

    func endTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        defer { activeTranscriptions.remove(transcriptionID) }
        try await capability.endTranscribe(transcriptionID: transcriptionID)
    }

    func events() -> AsyncStream<SttSessionEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: SttSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )

        continuation.onTermination = { [weak self] _ in
            _ = Task<Void, Never> { [weak self, identifier] in
                guard let self else { return }
                await self.removeSubscriber(id: identifier)
            }
        }

        // Register synchronously on the actor to avoid losing early events
        self.addSubscriber(id: identifier, continuation: continuation)
        self.startEventsIfNeeded()
        return stream
    }

    func teardown() async {
        let error = RealtimeErrorPayload(
            message: "Session cancelled",
            details: [
                "providerKind": snapshot.kind.rawValue,
                "connectionType": snapshot.connectionType.rawValue
            ]
        )
        await finish(with: .failed(error), alreadyDeliveredError: false)
        eventTask?.cancel()
        eventTask = nil
    }
}

private extension SttSession {

    func startEventsIfNeeded() {
        guard eventTask == nil else { return }
        let sessionCapability = capability
        let task = Task<Void, Never> { [weak self, sessionCapability] in
            let stream = sessionCapability.events()
            guard let self else { return }
            await self.consume(stream: stream)
        }
        eventTask = task
    }

    func consume(stream: AsyncStream<SttSessionEvent>) async {
        for await event in stream {
            await broadcast(event)
        }
        await finish(with: .completed, alreadyDeliveredError: false)
    }

    func broadcast(_ event: SttSessionEvent) async {
        guard outcome == nil else { return }

        handleTranscriptionLifecycleIfNeeded(event)

        for id in subscribers.keys {
            subscribers[id]?.continuation.yield(event)
        }

        if case let .error(error) = event {
            await finish(with: .failed(error), alreadyDeliveredError: true)
        }
    }

    func addSubscriber(
        id: UUID,
        continuation: AsyncStream<SttSessionEvent>.Continuation
    ) {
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
        await cancelActiveTranscriptions()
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

    func handleTranscriptionLifecycleIfNeeded(_ event: SttSessionEvent) {
        guard case let .transcription(streamEvent) = event else { return }
        switch streamEvent.event {
        case .preparing:
            break
        case .snapshot(_):
            break
        case .error, .finished:
            activeTranscriptions.remove(streamEvent.transcriptionID)
        }
    }

    func cancelActiveTranscriptions() async {
        guard activeTranscriptions.isEmpty == false else { return }
        let ids = activeTranscriptions
        activeTranscriptions.removeAll()
        for id in ids {
            try? await capability.endTranscribe(transcriptionID: id)
        }
    }

    private func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<SttSessionEvent>.Continuation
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
