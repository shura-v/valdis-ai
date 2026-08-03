import Foundation
import Logging

actor TtsSession {
    private struct PreparedSelection {
        var providerID: UUID
        var modelID: String
        var params: TTSParams
    }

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

    private enum PlaybackPhase: Equatable {
        case idle
        case preparing(UUID)
        case speaking(UUID)
        case stopping(UUID)

        var synthesisID: UUID? {
            switch self {
            case .idle:
                return nil
            case .preparing(let synthesisID),
                 .speaking(let synthesisID),
                 .stopping(let synthesisID):
                return synthesisID
            }
        }
    }

    private let snapshot: ProviderSnapshot
    private let capability: TtsCapability
    private let policy: SessionPolicy
    private let logger = Logger(label: "Sessions.TtsSession")

    private var subscribers: [UUID: Subscriber] = [:]
    private var eventTask: Task<Void, Never>?
    private var activePlaybackMetrics: ActivePlaybackMetrics?
    private var playbackPhase: PlaybackPhase = .idle
    private var preparedSelection: PreparedSelection?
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

    func prepareSelection(
        providerID: UUID?,
        resourceID: String?,
        params: TTSParams?
    ) throws {
        guard let providerID else {
            throw AppError(code: .tts(.selectionMissing))
        }
        guard providerID == snapshot.id else {
            throw AppError(code: .session(.providerChanged(.tts)))
        }
        guard let modelID = resourceID?.nonEmpty else {
            throw AppError(code: .tts(.selectionMissing))
        }
        guard let params, let voiceID = params.voiceID, voiceID.isEmpty == false else {
            throw AppError(code: .tts(.voiceNotSelected))
        }
        _ = voiceID
        preparedSelection = PreparedSelection(
            providerID: providerID,
            modelID: modelID,
            params: params
        )
    }

    func startPlayback(text: String, languageCode: String?) async throws -> AsyncStream<TextToSpeechEvent> {
        try Task.checkCancellation()
        let preparedSelection = try requirePreparedSelection()
        guard preparedSelection.providerID == snapshot.id else {
            throw AppError(code: .session(.providerChanged(.tts)))
        }

        let synthesisID = UUID()
        let request = TtsSynthesisRequest(
            synthesisID: synthesisID,
            text: text,
            modelID: preparedSelection.modelID,
            languageCode: languageCode,
            params: preparedSelection.params
        )

        return AsyncStream { continuation in
            let task = Task { [weak self] in
                guard let self else { return }
                await self.runPlayback(
                    request: request,
                    continuation: continuation
                )
            }

            continuation.onTermination = { [weak self] termination in
                task.cancel()
                guard case .cancelled = termination else { return }
                Task { [weak self] in
                    guard let self else { return }
                    await self.cancelPlaybackIfCurrent(request.synthesisID)
                }
            }
        }
    }

    func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        if playbackPhase.synthesisID != nil {
            try await cancelActivePlayback()
        }
        updatePlaybackPhase(.preparing(request.synthesisID))
        let voiceID = request.params?.voiceID?.nonEmpty ?? request.modelID
        activePlaybackMetrics = ActivePlaybackMetrics(
            synthesisID: request.synthesisID,
            voiceID: voiceID
        )
        do {
            try await capability.startSynthesis(request)
        } catch {
            activePlaybackMetrics = nil
            if playbackPhase == .preparing(request.synthesisID) {
                updatePlaybackPhase(.idle)
            }
            throw error
        }
    }

    func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        let previousPhase = playbackPhase
        if playbackPhase.synthesisID == cancellation.synthesisID {
            updatePlaybackPhase(.stopping(cancellation.synthesisID))
        }
        do {
            try await capability.cancelSynthesis(cancellation)
        } catch {
            if playbackPhase == .stopping(cancellation.synthesisID) {
                updatePlaybackPhase(previousPhase)
            }
            throw error
        }
    }

    func stopPlayback() async throws {
        try Task.checkCancellation()
        guard let synthesisID = playbackPhase.synthesisID else { return }
        try await cancelSynthesis(TtsSynthesisCancellation(synthesisID: synthesisID))
    }

    func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try Task.checkCancellation()
        try await capability.setOutputPaused(paused, synthesisID: synthesisID)
    }

    func setOutputPaused(_ paused: Bool) async throws {
        try Task.checkCancellation()
        guard let synthesisID = playbackPhase.synthesisID else { return }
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

    func playbackState() -> TtsPlaybackState {
        switch playbackPhase {
        case .idle:
            return .idle
        case .preparing:
            return .preparing
        case .speaking:
            return .speaking
        case .stopping:
            return .stopping
        }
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
        try? await cancelActivePlayback()
        preparedSelection = nil
        updatePlaybackPhase(.idle)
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
        let localSubscribers = subscribers
        subscribers.removeAll()
        for subscriber in localSubscribers.values {
            subscriber.continuation.yield(.error(error))
            subscriber.continuation.finish()
        }
        eventTask?.cancel()
        eventTask = nil
    }
}

private extension TtsSession {
    private func requirePreparedSelection() throws -> PreparedSelection {
        guard let preparedSelection else {
            throw AppError(code: .tts(.voiceNotSelected))
        }
        return preparedSelection
    }

    func runPlayback(
        request: TtsSynthesisRequest,
        continuation: AsyncStream<TextToSpeechEvent>.Continuation
    ) async {
        do {
            let stream = events()
            try await startSynthesis(request)
            if let appError = await forwardPlaybackEvents(
                stream: stream,
                synthesisID: request.synthesisID,
                continuation: continuation
            ) {
                continuation.yield(.failed(request.synthesisID, appError))
            }
        } catch is CancellationError {
            logger.debug(
                "TTS playback cancelled",
                metadata: ["synthesisId": .string(request.synthesisID.uuidString)]
            )
        } catch {
            let appError = mapPlaybackError(error)
            logger.warning(
                "TTS playback failed",
                metadata: [
                    "synthesisId": .string(request.synthesisID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            continuation.yield(.failed(request.synthesisID, appError))
        }

        continuation.finish()
    }

    func forwardPlaybackEvents(
        stream: AsyncStream<TtsSessionEvent>,
        synthesisID: UUID,
        continuation: AsyncStream<TextToSpeechEvent>.Continuation
    ) async -> AppError? {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            if Task.isCancelled {
                return nil
            }
            switch event {
            case let .playback(playback):
                guard playback.synthesisID == synthesisID else { continue }
                switch playback.event {
                case .started:
                    continuation.yield(.started(synthesisID))
                case .finished, .cancelled:
                    return nil
                }
            case let .error(error):
                return AppError.from(realtimePayload: error)
            case let .disconnected(disconnection):
                if let appError = disconnection.appError {
                    return appError
                }
                return AppError(
                    code: .session(.unavailable(.tts)),
                    details: AppErrorDetails([
                        "provider_error": "tts_disconnected",
                        "provider_reason": disconnection.reason ?? "TTS capability disconnected"
                    ])
                )
            case .amplitude:
                continue
            case .connected, .voiceListResponse, .playbackStateChanged:
                continue
            }
        }
        return AppError(
            code: .tts(.playbackEndedEarly),
            details: AppErrorDetails([
                "provider_error": "tts_playback_ended_early",
                "provider_kind": snapshot.kind.rawValue,
                "synthesis_id": synthesisID.uuidString
            ])
        )
    }

    func mapPlaybackError(_ error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        return AppError.from(error)
    }

    func cancelActivePlayback() async throws {
        guard let synthesisID = playbackPhase.synthesisID else { return }
        let previousPhase = playbackPhase
        updatePlaybackPhase(.stopping(synthesisID))
        do {
            try await capability.cancelSynthesis(TtsSynthesisCancellation(synthesisID: synthesisID))
        } catch {
            if playbackPhase == .stopping(synthesisID) {
                updatePlaybackPhase(previousPhase)
            }
            throw error
        }
    }

    func cancelPlaybackIfCurrent(_ synthesisID: UUID) async {
        guard playbackPhase.synthesisID == synthesisID else { return }
        try? await cancelSynthesis(TtsSynthesisCancellation(synthesisID: synthesisID))
    }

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
        finishEventStream()
    }

    func broadcast(_ event: TtsSessionEvent) async {
        updatePlaybackPhase(event)
        handleMetrics(event)

        for id in subscribers.keys {
            subscribers[id]?.continuation.yield(event)
        }
    }

    func addSubscriber(
        id: UUID,
        continuation: AsyncStream<TtsSessionEvent>.Continuation
    ) {
        subscribers[id] = Subscriber(continuation: continuation)
        continuation.yield(.playbackStateChanged(playbackState()))
    }

    func removeSubscriber(id: UUID) async {
        subscribers.removeValue(forKey: id)
    }

    func finishEventStream() {
        eventTask = nil
        activePlaybackMetrics = nil
        updatePlaybackPhase(.idle)

        let localSubscribers = subscribers
        subscribers.removeAll()
        for subscriber in localSubscribers.values {
            subscriber.continuation.finish()
        }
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

    private func updatePlaybackPhase(_ event: TtsSessionEvent) {
        switch event {
        case let .playbackStateChanged(state):
            _ = state
            break
        case let .playback(playbackEvent):
            guard playbackPhase.synthesisID == playbackEvent.synthesisID else { return }
            switch playbackEvent.event {
            case .started:
                guard playbackPhase == .preparing(playbackEvent.synthesisID) else { return }
                updatePlaybackPhase(.speaking(playbackEvent.synthesisID))
            case .finished, .cancelled:
                updatePlaybackPhase(.idle)
            }
        case .error, .disconnected:
            updatePlaybackPhase(.idle)
        case .connected, .voiceListResponse, .amplitude:
            break
        }
    }

    private func updatePlaybackPhase(_ phase: PlaybackPhase) {
        guard playbackPhase != phase else { return }
        playbackPhase = phase
        let state = playbackState()
        for id in subscribers.keys {
            subscribers[id]?.continuation.yield(.playbackStateChanged(state))
        }
    }

}
