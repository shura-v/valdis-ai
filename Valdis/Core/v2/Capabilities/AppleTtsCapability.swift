import AVFoundation
import Foundation
import Logging

final actor AppleTtsCapability: TtsCapability {
    struct SpeechService: Sendable {
        var listVoices: @Sendable () async throws -> [TTSVoice]
        var startSynthesis:
            @Sendable (
                _ request: TtsSynthesisRequest,
                _ onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
            ) async throws -> Void
        var cancelSynthesis:
            @Sendable (
                _ id: UUID,
                _ onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
            ) async -> Void

        init(
            listVoices: @escaping @Sendable () async throws -> [TTSVoice],
            startSynthesis:
                @escaping @Sendable (
                    _ request: TtsSynthesisRequest,
                    _ onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
                ) async throws -> Void,
            cancelSynthesis:
                @escaping @Sendable (
                    _ id: UUID,
                    _ onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
                ) async -> Void
        ) {
            self.listVoices = listVoices
            self.startSynthesis = startSynthesis
            self.cancelSynthesis = cancelSynthesis
        }

        init(
            listVoices: @escaping @Sendable () async throws -> [TTSVoice],
            startSynthesis: @escaping @Sendable (_ request: TtsSynthesisRequest) async throws -> Void,
            cancelSynthesis: @escaping @Sendable (_ id: UUID) async -> Void
        ) {
            self.listVoices = listVoices
            self.startSynthesis = { request, _ in
                try await startSynthesis(request)
            }
            self.cancelSynthesis = { id, _ in
                await cancelSynthesis(id)
            }
        }
    }

    private let snapshot: ProviderSnapshot
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Capabilities.AppleTtsCapability")
    private let service: SpeechService

    private var continuation: AsyncStream<TtsSessionEvent>.Continuation?
    private var continuationToken: UUID?
    private var hasEmittedConnected = false
    private var pendingEvents: [TtsSessionEvent] = []
    private var amplitudeTask: Task<Void, Never>?
    private var isPaused = false

    init(
        snapshot: ProviderSnapshot,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: SpeechService = .live
    ) {
        self.snapshot = snapshot
        self.eventBufferLimit = eventBufferLimit
        self.service = service
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }

    nonisolated func listModels(_ request: TtsModelListRequest) async throws {
        try await performListVoices(request)
    }

    nonisolated func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        try await performStartSynthesis(request)
    }

    nonisolated func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try await performCancelSynthesis(cancellation)
    }

    nonisolated func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try await performSetPaused(paused, synthesisID: synthesisID)
    }

    nonisolated func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream(
            bufferingPolicy: .bufferingOldest(eventBufferLimit)
        ) { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.install(continuation: continuation)
            }
        }
    }
}

extension AppleTtsCapability {
    fileprivate func performListVoices(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        do {
            let voices = try await service.listVoices()
            let event = TtsVoiceListResponseEvent(requestID: request.requestID, voices: voices)
            emit(.voiceListResponse(event))
        } catch {
            logger.error(
                "Failed to list Apple TTS voices",
                metadata: [
                    "providerKind": .string(snapshot.kind.rawValue),
                    "error": .string(String(describing: error)),
                ]
            )
            throw error
        }
    }

    fileprivate func performStartSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        var resolvedRequest = resolveRequestForSynthesis(request)
        if isPaused {
            var params = resolvedRequest.params ?? TTSParams()
            params.volume = 0
            resolvedRequest = TtsSynthesisRequest(
                synthesisID: resolvedRequest.synthesisID,
                text: resolvedRequest.text,
                modelID: resolvedRequest.modelID,
                params: params
            )
        }
        let eventHandler = makePlaybackEventHandler()
        do {
            try await service.startSynthesis(resolvedRequest, eventHandler)
        } catch {
            logger.error(
                "Failed to start synthesis",
                metadata: [
                    "providerKind": .string(snapshot.kind.rawValue),
                    "error": .string(String(describing: error)),
                    "synthesisID": .string(request.synthesisID.uuidString),
                ]
            )
            throw error
        }
    }

    fileprivate func performCancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        let eventHandler = makePlaybackEventHandler()
        await service.cancelSynthesis(cancellation.synthesisID, eventHandler)
    }

    fileprivate func performSetPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try Task.checkCancellation()
        isPaused = paused
        await AppleTtsPlaybackRegistry.shared.setPaused(paused, synthesisID: synthesisID)
    }

    fileprivate func install(continuation: AsyncStream<TtsSessionEvent>.Continuation) {
        let token = UUID()
        continuationToken = token
        self.continuation = continuation
        continuation.onTermination = { [weak self, token] _ in
            guard let self else { return }
            Task {
                await handleTermination(for: token)
            }
        }

        if hasEmittedConnected == false {
            continuation.yield(.connected)
            hasEmittedConnected = true
        }

        if pendingEvents.isEmpty == false {
            let events = pendingEvents
            pendingEvents.removeAll(keepingCapacity: true)
            for event in events {
                continuation.yield(event)
            }
        }
    }

    fileprivate func emit(_ event: TtsSessionEvent) {
        if let continuation {
            continuation.yield(event)
            return
        }

        pendingEvents.append(event)
        if pendingEvents.count > eventBufferLimit {
            pendingEvents.removeFirst(pendingEvents.count - eventBufferLimit)
        }
    }

    fileprivate func handleTermination(for token: UUID) {
        guard token == continuationToken else { return }
        continuation = nil
        continuationToken = nil
        hasEmittedConnected = false
        stopAmplitudePump(sendTrailingZero: false)
        pendingEvents.removeAll(keepingCapacity: true)
    }

    fileprivate func resolveRequestForSynthesis(_ request: TtsSynthesisRequest) -> TtsSynthesisRequest {
        guard request.modelID.isEmpty == false else { return request }

        let normalizedParams: TTSParams?
        if var params = request.params {
            if params.voiceID == nil {
                params.voiceID = request.modelID
            }
            normalizedParams = params
        } else {
            var params = TTSParams()
            params.voiceID = request.modelID
            normalizedParams = params
        }

        if normalizedParams == request.params {
            return request
        }

        return TtsSynthesisRequest(
            synthesisID: request.synthesisID,
            text: request.text,
            modelID: request.modelID,
            params: normalizedParams
        )
    }

    fileprivate func makePlaybackEventHandler() -> @Sendable (TtsPlaybackStreamEvent) -> Void {
        { [weak self] event in
            Task { [weak self] in
                await self?.emitPlaybackEvent(event)
            }
        }
    }

    fileprivate func emitPlaybackEvent(_ event: TtsPlaybackStreamEvent) {
        switch event.event {
        case .started:
            startAmplitudePump()
        case .finished, .cancelled:
            stopAmplitudePump(sendTrailingZero: true)
        }
        emit(.playback(event))
    }

    fileprivate func startAmplitudePump() {
        amplitudeTask?.cancel()
        amplitudeTask = Task { [weak self] in
            var level: Double = 0.5
            var target: Double = 0.5

            while Task.isCancelled == false {
                target = Double.random(in: 0.25...0.9)
                level = 0.6 * level + 0.4 * target

                await self?.emit(.amplitude(level))

                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    fileprivate func stopAmplitudePump(sendTrailingZero: Bool) {
        amplitudeTask?.cancel()
        amplitudeTask = nil
        guard sendTrailingZero else { return }
        emit(.amplitude(0))
    }
}

extension AppleTtsCapability.SpeechService {
    static var live: Self {
        Self(
            listVoices: {
                await AppleTTSVoiceCatalog.shared.load(forceRefresh: false)
            },
            startSynthesis: { request, onEvent in
                try await AppleTtsPlaybackRegistry.shared.start(
                    id: request.synthesisID,
                    text: request.text,
                    params: request.params,
                    onEvent: onEvent
                )
            },
            cancelSynthesis: { synthesisID, onEvent in
                await AppleTtsPlaybackRegistry.shared.cancel(
                    id: synthesisID,
                    onEvent: onEvent
                )
            }
        )
    }
}

private actor AppleTtsPlaybackRegistry {
    static let shared = AppleTtsPlaybackRegistry()
    private let logger = Logger(label: "Capabilities.AppleTtsPlaybackRegistry")

    private struct PlaybackEntry: @unchecked Sendable {
        let id: UUID
        let playback: AppleSynthPlayback
        let eventsTask: Task<Void, Never>
        let onEvent: @Sendable (TtsPlaybackStreamEvent) -> Void
    }

    private var activePlayback: PlaybackEntry?
    private var isPaused = false

    func start(
        id: UUID,
        text: String,
        params: TTSParams?,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
    ) async throws {
        await stopActivePlaybackIfNeeded()

        let paused = self.isPaused
        let playback = try await MainActor.run { () throws -> AppleSynthPlayback in
            let utterance = AVSpeechUtterance(string: text)
            var baseVolume: Float = utterance.volume
            if let params {
                if let id = params.voiceID, let voice = AVSpeechSynthesisVoice(identifier: id) {
                    utterance.voice = voice
                }
                if let rate = params.rate {
                    utterance.rate = max(0.0, min(rate, 1.0)) * AVSpeechUtteranceDefaultSpeechRate
                }
                if let pitch = params.pitch {
                    utterance.pitchMultiplier = max(0.5, min(pitch, 2.0))
                }
                if let volume = params.volume {
                    utterance.volume = max(0.0, min(volume, 1.0))
                }
            }

            baseVolume = utterance.volume

            if paused {
                utterance.volume = 0
            }

            let synthesizer = AVSpeechSynthesizer()
            let playback = AppleSynthPlayback(
                synthesizer: synthesizer,
                utterance: utterance,
                baseVolume: baseVolume
            )
            synthesizer.speak(utterance)
            return playback
        }

        let events = await MainActor.run { playback.events() }
        let task = Task { [weak self] in
            for await playbackEvent in events {
                guard let self else { return }
                await self.handlePlaybackEvent(
                    playbackEvent,
                    synthesisID: id,
                    onEvent: onEvent
                )
            }
            await self?.finishActivePlayback(id: id)
        }

        activePlayback = PlaybackEntry(
            id: id,
            playback: playback,
            eventsTask: task,
            onEvent: onEvent
        )

        if paused {
            await MainActor.run {
                playback.setPaused(true)
            }
        }
    }

    func cancel(
        id: UUID,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
    ) async {
        _ = onEvent
        guard let entry = activePlayback,
            entry.id == id
        else { return }
        await stopActivePlaybackIfNeeded()
    }

    private func handlePlaybackEvent(
        _ playbackEvent: AppleSynthPlayback.Event,
        synthesisID: UUID,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
    ) async {
        switch playbackEvent {
        case .started:
            emit(
                TtsPlaybackStreamEvent(synthesisID: synthesisID, event: .started),
                onEvent: onEvent
            )
        case .finished:
            emit(
                TtsPlaybackStreamEvent(synthesisID: synthesisID, event: .finished),
                onEvent: onEvent
            )
        case .cancelled:
            emit(
                TtsPlaybackStreamEvent(synthesisID: synthesisID, event: .cancelled),
                onEvent: onEvent
            )
        }
    }

    private func stopActivePlaybackIfNeeded() async {
        guard let entry = activePlayback else { return }
        await MainActor.run {
            entry.playback.stop()
        }
        await entry.eventsTask.value
        await deactivateAudioSessionIfNeeded()
    }

    func setPaused(_ paused: Bool, synthesisID: UUID) async {
        isPaused = paused
        guard let entry = activePlayback, entry.id == synthesisID else { return }
        await MainActor.run {
            entry.playback.setPaused(paused)
        }
    }

    private func finishActivePlayback(id: UUID) async {
        guard let entry = activePlayback,
            entry.id == id
        else { return }
        activePlayback = nil
        await deactivateAudioSessionIfNeeded()
    }

    private func emit(
        _ event: TtsPlaybackStreamEvent,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
    ) {
        onEvent(event)
    }

    private func deactivateAudioSessionIfNeeded() async {
        #if os(iOS)
            await MainActor.run {
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setActive(false, options: [.notifyOthersOnDeactivation])
                    logger.debug("Audio session deactivated after TTS playback")
                } catch {
                    logger.warning(
                        "Failed to deactivate audio session after TTS playback",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
            }
        #endif
    }
}
