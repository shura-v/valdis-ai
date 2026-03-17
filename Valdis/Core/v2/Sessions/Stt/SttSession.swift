import Foundation

actor SttSession {
    private struct Subscriber {
        var continuation: AsyncStream<SttSessionEvent>.Continuation
    }

    private enum TerminationOutcome {
        case completed
    }

    private let snapshot: ProviderSnapshot
    private let capability: SttCapability
    private let policy: SessionPolicy

    private var subscribers: [UUID: Subscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?
    private var currentTranscriptionID: UUID?
    private let supportedLanguagesValue: [String]?

    init(
        snapshot: ProviderSnapshot,
        capability: SttCapability,
        policy: SessionPolicy
    ) {
        self.snapshot = snapshot
        self.capability = capability
        self.policy = policy
        self.supportedLanguagesValue = capability.supportedLanguages
    }

    deinit {
        eventTask?.cancel()
    }

    func modelProvisioning() -> ModelProvisioning? {
        capability.modelProvisioning
    }

    nonisolated func supportedLanguages() -> [String]? {
        supportedLanguagesValue
    }

    func listModels(_ request: SttModelListRequest) async throws {
        try Task.checkCancellation()
        try await capability.listModels(request)
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try Task.checkCancellation()
        if let ongoingID = currentTranscriptionID {
            await cancelTranscriptionIfNeeded(transcriptionID: ongoingID)
        }
        currentTranscriptionID = request.transcriptionID
        do {
            try await capability.startTranscribe(request)
        } catch {
            if currentTranscriptionID == request.transcriptionID {
                currentTranscriptionID = nil
            }
            throw error
        }
    }

    func endTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        defer {
            if currentTranscriptionID == transcriptionID {
                currentTranscriptionID = nil
            }
        }
        try await capability.endTranscribe(transcriptionID: transcriptionID)
    }

    func pauseTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        guard currentTranscriptionID == transcriptionID else {
            throw AppError(
                code: .stt(.transcriptionNotFound),
                details: AppErrorDetails([
                    "transcription_id": transcriptionID.uuidString
                ])
            )
        }
        try await capability.pauseTranscribe(transcriptionID: transcriptionID)
    }

    func resumeTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        guard currentTranscriptionID == transcriptionID else {
            throw AppError(
                code: .stt(.transcriptionNotFound),
                details: AppErrorDetails([
                    "transcription_id": transcriptionID.uuidString
                ])
            )
        }
        try await capability.resumeTranscribe(transcriptionID: transcriptionID)
    }

    func setInputSuppressed(_ isSuppressed: Bool) async {
        await capability.setInputSuppressed(isSuppressed)
    }

    func events() -> AsyncStream<SttSessionEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: SttSessionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )

        continuation.onTermination = { [weak self] _ in
            Task<Void, Never> { [weak self, identifier] in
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
        await finish(with: .completed)
        eventTask?.cancel()
        eventTask = nil
    }
}

private extension SttSession {

    func startEventsIfNeeded() {
        guard eventTask == nil else { return }
        let sessionCapability = capability
        let task = Task<Void, Never> { [weak self, sessionCapability] in
            guard let self else { return }
            let stream = sessionCapability.events()
            await self.consume(stream: stream)
        }
        eventTask = task
    }

    func consume(stream: AsyncStream<SttSessionEvent>) async {
        for await event in stream {
            await broadcast(event)
        }
        await finish(with: .completed)
    }

    func broadcast(_ event: SttSessionEvent) async {
        guard outcome == nil else { return }

        handleTranscriptionLifecycleIfNeeded(event)

        for id in subscribers.keys {
            subscribers[id]?.continuation.yield(event)
        }

        if case .error = event {
            return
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
        with outcome: TerminationOutcome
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
        }
    }

    func handleTranscriptionLifecycleIfNeeded(_ event: SttSessionEvent) {
        guard case let .transcription(streamEvent) = event else { return }
        switch streamEvent.event {
        case .error, .finished:
            if currentTranscriptionID == streamEvent.transcriptionID {
                currentTranscriptionID = nil
            }
        default:
            break
        }
    }

    func cancelActiveTranscriptions() async {
        guard let transcriptionID = currentTranscriptionID else { return }
        currentTranscriptionID = nil
        try? await capability.endTranscribe(transcriptionID: transcriptionID)
    }

    func cancelTranscriptionIfNeeded(transcriptionID: UUID) async {
        guard currentTranscriptionID == transcriptionID else { return }
        currentTranscriptionID = nil
        try? await capability.endTranscribe(transcriptionID: transcriptionID)
    }

    private func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<SttSessionEvent>.Continuation
    ) {
        switch outcome {
        case .completed:
            continuation.finish()
        }
    }
}
