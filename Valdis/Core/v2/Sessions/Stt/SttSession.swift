import Foundation

actor SttSession {
    private struct Subscriber {
        var continuation: AsyncStream<SttSessionEvent>.Continuation
    }

    private struct TranscriptionSubscriber {
        var continuation: AsyncStream<TranscriptionEvent>.Continuation
    }

    private enum TerminationOutcome {
        case completed
    }

    private let snapshot: ProviderSnapshot
    private let capability: SttCapability
    private let policy: SessionPolicy

    private var subscribers: [UUID: Subscriber] = [:]
    private var transcriptionSubscribers: [UUID: TranscriptionSubscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?
    private var transcriptionPhase: TranscriptionPhase = .idle
    private var nextGeneration: UInt64 = 0
    private let supportedLanguagesValue: [String]?

    private enum TranscriptionPhase: Equatable {
        case idle
        case starting(UInt64)
        case recording(UInt64)
        case stopping(UInt64)

        var generation: UInt64? {
            switch self {
            case .idle:
                return nil
            case .starting(let generation),
                 .recording(let generation),
                 .stopping(let generation):
                return generation
            }
        }

        var isRecording: Bool {
            if case .recording = self {
                return true
            }
            return false
        }
    }

    enum TranscriptionState: Equatable, Sendable {
        case idle
        case starting
        case recording
        case stopping
    }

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

    func health(resourceID: String) async throws -> SttResourceHealth {
        try Task.checkCancellation()
        return try await capability.health(resourceID: resourceID)
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try Task.checkCancellation()
        startEventsIfNeeded()
        if transcriptionPhase.generation != nil {
            await cancelActiveTranscription()
        }
        let generation = reserveGeneration()
        transcriptionPhase = .starting(generation)
        do {
            try await capability.startTranscribe(
                SttStartCommand(
                    request: request,
                    generation: generation
                )
            )
        } catch {
            if transcriptionPhase == .starting(generation) {
                transcriptionPhase = .idle
            }
            throw error
        }
    }

    func endTranscribe() async {
        guard let generation = transcriptionPhase.generation else { return }
        transcriptionPhase = .stopping(generation)
        await capability.endTranscribe()
        if transcriptionPhase == .stopping(generation) {
            transcriptionPhase = .idle
        }
    }

    func pauseTranscribe() async throws {
        try Task.checkCancellation()
        guard transcriptionPhase.isRecording else {
            throw AppError(code: .stt(.transcriptionNotFound))
        }
        try await capability.pauseTranscribe()
    }

    func resumeTranscribe() async throws {
        try Task.checkCancellation()
        guard transcriptionPhase.isRecording else {
            throw AppError(code: .stt(.transcriptionNotFound))
        }
        try await capability.resumeTranscribe()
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

    func transcriptionEvents() -> AsyncStream<TranscriptionEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: TranscriptionEvent.self,
            bufferingPolicy: .bufferingOldest(policy.eventBufferLimit)
        )

        continuation.onTermination = { [weak self] _ in
            Task<Void, Never> { [weak self, identifier] in
                guard let self else { return }
                await self.removeTranscriptionSubscriber(id: identifier)
            }
        }

        addTranscriptionSubscriber(id: identifier, continuation: continuation)
        startEventsIfNeeded()
        return stream
    }

    func transcriptionState() -> TranscriptionState {
        switch transcriptionPhase {
        case .idle:
            return .idle
        case .starting:
            return .starting
        case .recording:
            return .recording
        case .stopping:
            return .stopping
        }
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

        if case let .transcription(streamEvent) = event {
            let transcriptionEvent = applyTranscriptionEvent(streamEvent)
            for id in transcriptionSubscribers.keys {
                if let transcriptionEvent {
                    transcriptionSubscribers[id]?.continuation.yield(transcriptionEvent)
                }
            }
        }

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

    func addTranscriptionSubscriber(
        id: UUID,
        continuation: AsyncStream<TranscriptionEvent>.Continuation
    ) {
        if let outcome {
            replayTermination(outcome, to: continuation)
            return
        }

        transcriptionSubscribers[id] = TranscriptionSubscriber(continuation: continuation)
    }

    func removeSubscriber(id: UUID) async {
        subscribers.removeValue(forKey: id)
    }

    func removeTranscriptionSubscriber(id: UUID) async {
        transcriptionSubscribers.removeValue(forKey: id)
    }

    private func finish(
        with outcome: TerminationOutcome
    ) async {
        guard self.outcome == nil else { return }
        await cancelActiveTranscriptions()
        self.outcome = outcome

        let localSubscribers = subscribers
        let localTranscriptionSubscribers = transcriptionSubscribers
        subscribers.removeAll()
        transcriptionSubscribers.removeAll()

        switch outcome {
        case .completed:
            for subscriber in localSubscribers.values {
                subscriber.continuation.finish()
            }
            for subscriber in localTranscriptionSubscribers.values {
                subscriber.continuation.finish()
            }
        }
    }

    func cancelActiveTranscriptions() async {
        await cancelActiveTranscription()
    }

    func cancelActiveTranscription() async {
        guard transcriptionPhase.generation != nil else { return }
        transcriptionPhase = .idle
        await capability.endTranscribe()
    }

    func reserveGeneration() -> UInt64 {
        nextGeneration &+= 1
        return nextGeneration
    }

    func applyTranscriptionEvent(
        _ event: SttTranscriptionStreamEvent
    ) -> TranscriptionEvent? {
        let activeGeneration = transcriptionPhase.generation

        switch event.payload {
        case .started, .transcriptedSegments:
            if case let .starting(generation) = transcriptionPhase,
               generation == event.generation {
                transcriptionPhase = .recording(generation)
            }
        case .finished, .error:
            if activeGeneration == event.generation {
                transcriptionPhase = .idle
            }
        }

        switch event.payload {
        case .started:
            guard transcriptionPhase.generation == event.generation else {
                return nil
            }
            return .started

        case let .transcriptedSegments(snapshot):
            guard transcriptionPhase.generation == event.generation else {
                return nil
            }
            return .transcriptedSegments(snapshot)

        case .finished:
            guard activeGeneration == event.generation else {
                return nil
            }
            return .finished

        case let .error(error):
            guard activeGeneration == event.generation else {
                return nil
            }
            return .error(error)
        }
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

    private func replayTermination(
        _ outcome: TerminationOutcome,
        to continuation: AsyncStream<TranscriptionEvent>.Continuation
    ) {
        switch outcome {
        case .completed:
            continuation.finish()
        }
    }
}
