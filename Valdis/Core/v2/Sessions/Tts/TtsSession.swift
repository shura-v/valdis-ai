import Foundation
import Logging

actor TtsSession {
    private struct Subscriber {
        var continuation: AsyncStream<TtsSessionEvent>.Continuation
    }

    private struct ActivePlaybackMetrics {
        var synthesisID: UUID
        var voiceID: String
        var meanAmplitudeSum: Double = 0
        var sampleCount: Int = 0

        mutating func record(level: Double) {
            meanAmplitudeSum += level
            sampleCount += 1
        }

        var averageAmplitude: Double {
            guard sampleCount > 0 else { return 0 }
            return meanAmplitudeSum / Double(sampleCount)
        }
    }

    private enum TerminationOutcome {
        case completed
        case failed(RealtimeErrorPayload)
    }

    private let snapshot: ProviderSnapshot
    private let capability: TtsCapability
    private let policy: SessionPolicy
    private let logger = Logger(label: "Sessions.TtsSession")

    private var subscribers: [UUID: Subscriber] = [:]
    private var outcome: TerminationOutcome?
    private var eventTask: Task<Void, Never>?
    private var activePlaybackMetrics: ActivePlaybackMetrics?
    private var voiceNamesByID: [String: String] = [:]

    init(
        snapshot: ProviderSnapshot,
        capability: TtsCapability,
        policy: SessionPolicy
    ) {
        self.snapshot = snapshot
        self.capability = capability
        self.policy = policy
    }

    deinit {
        eventTask?.cancel()
    }

    func listModels(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        try await capability.listModels(request)
    }

    func prewarm(_ request: TtsPrewarmRequest) async throws {
        try Task.checkCancellation()
        try await capability.prewarm(request)
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        let voiceID = request.params?.voiceID?.nonEmpty ?? request.modelID
        activePlaybackMetrics = ActivePlaybackMetrics(
            synthesisID: request.synthesisID,
            voiceID: voiceID
        )
        do {
            try await capability.startSynthesis(request)
        } catch {
            activePlaybackMetrics = nil
            throw error
        }
    }

    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        try await capability.cancelSynthesis(cancellation)
    }

    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try Task.checkCancellation()
        try await capability.setOutputPaused(paused, synthesisID: synthesisID)
    }

    func supportsPause() -> Bool {
        capability.supportsPause
    }

    func modelProvisioning() -> ModelProvisioning? {
        capability.modelProvisioning
    }

    func supportedLanguages() async -> [String]? {
        await capability.supportedLanguages()
    }

    func events() -> AsyncStream<TtsSessionEvent> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: TtsSessionEvent.self,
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

    func teardown(reason: SessionDisconnectReason = .explicitReset) async {
        let appError: AppError
        switch reason {
        case .selectionChanged:
            appError = AppError(
                code: .session(.providerChanged(.tts)),
                details: AppErrorDetails([
                    "provider_error": "tts_session_selection_changed"
                ])
            )
        case .explicitReset, .idleEviction:
            appError = AppError(
                code: .tts(.sessionReset),
                details: AppErrorDetails([
                    "provider_error": "tts_session_reset"
                ])
            )
        case .networkLost:
            appError = AppError(
                code: .session(.unavailable(.tts)),
                details: AppErrorDetails([
                    "provider_error": "tts_session_disconnected"
                ])
            )
        }
        let error = appError.realtimePayload(
            extraDetails: [
                "providerKind": snapshot.kind.rawValue,
                "connectionType": snapshot.connectionType.rawValue,
                "disconnectReason": String(describing: reason)
            ]
        )
        await finish(with: .failed(error), alreadyDeliveredError: false)
        eventTask?.cancel()
        eventTask = nil
    }
}

private extension TtsSession {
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
    func consume(stream: AsyncStream<TtsSessionEvent>) async {
        for await event in stream {
            await broadcast(event)
        }
        await finish(with: .completed, alreadyDeliveredError: false)
    }

    func broadcast(_ event: TtsSessionEvent) async {
        guard outcome == nil else { return }

        handleMetrics(event)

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

    func handleMetrics(_ event: TtsSessionEvent) {
        switch event {
        case let .voiceListResponse(response):
            for voice in response.voices {
                voiceNamesByID[voice.id] = voice.name
            }

        case let .amplitude(level):
            activePlaybackMetrics?.record(level: level)

        case let .playback(playbackEvent):
            guard playbackEvent.event == .finished || playbackEvent.event == .cancelled else { return }
            guard let metrics = activePlaybackMetrics, metrics.synthesisID == playbackEvent.synthesisID else { return }
            let voiceName = voiceNamesByID[metrics.voiceID] ?? metrics.voiceID
            logger.debug(
                "[TTS_METRICS] playback summary",
                metadata: [
                    "providerKind": .string(snapshot.kind.rawValue),
                    "voice": .string(voiceName),
                    "averageAmplitude": .stringConvertible(metrics.averageAmplitude)
                ]
            )
            activePlaybackMetrics = nil

        case .error:
            activePlaybackMetrics = nil

        default:
            break
        }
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
