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
    private var amplitudeProfile = SyntheticAmplitudeProfile()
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
    nonisolated var supportsPause: Bool { true }
    nonisolated func supportedLanguages() async -> [String]? {
        await performSupportedLanguages()
    }

    nonisolated func listModels(_ request: TtsModelListRequest) async throws {
        try await performListVoices(request)
    }

    nonisolated func prewarm(_ request: TtsPrewarmRequest) async throws {}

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
    fileprivate func performSupportedLanguages() async -> [String]? {
        do {
            let voices = try await service.listVoices()
            let codes = voices.reduce(into: Set<String>()) { result, voice in
                if let code = AppLanguage.normalizedSettingsLanguageIdentifier(voice.language) {
                    result.insert(code)
                }
            }
            return codes.isEmpty ? [] : Array(codes)
        } catch {
            logger.warning(
                "Failed to resolve Apple TTS supported languages",
                metadata: [
                    "providerKind": .string(snapshot.kind.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }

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
            throw AppError.from(error)
        }
    }

    fileprivate func performStartSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        let resolvedRequest = resolveRequestForSynthesis(request)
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
            throw AppError.from(error)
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
        if paused {
            stopAmplitudePump(sendTrailingZero: true)
        } else {
            startAmplitudePump()
        }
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
        request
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
            if isPaused {
                stopAmplitudePump(sendTrailingZero: true)
            } else {
                startAmplitudePump()
            }
        case .finished, .cancelled:
            isPaused = false
            stopAmplitudePump(sendTrailingZero: true)
        }
        emit(.playback(event))
    }

    fileprivate func startAmplitudePump() {
        amplitudeTask?.cancel()
        amplitudeTask = Task { [weak self] in
            while Task.isCancelled == false {
                guard let self else { return }
                let meanLevel = await self.nextAmplitudeSample()
                await self.emit(.amplitude(meanLevel))

                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    fileprivate func stopAmplitudePump(sendTrailingZero: Bool) {
        amplitudeTask?.cancel()
        amplitudeTask = nil
        amplitudeProfile.reset()
        guard sendTrailingZero else { return }
        emit(.amplitude(0))
    }

    fileprivate func nextAmplitudeSample() -> Double {
        amplitudeProfile.nextSample()
    }
}

struct SyntheticAmplitudeProfile: Sendable {
    private static let closedHoldFrames = 3
    private static let softHoldFrames = 2
    private static let openHoldFrames = 2
    private static let accentHoldFrames = 1
    private static let targetMax = 0.14
    private static let outputMax = 0.18
    private static let deadZone = 0.018
    private static let contrastExponent = 1.2
    private static let attackBlend = 0.58
    private static let releaseBlend = 0.2

    private var currentLevel: Double = 0
    private var currentTarget: Double = 0
    private var holdFramesRemaining = 0

    mutating func nextSample(
        bucket: Double = Double.random(in: 0...1),
        targetRandom: Double = Double.random(in: 0...1)
    ) -> Double {
        if holdFramesRemaining <= 0 {
            let nextSegment = segment(for: bucket, targetRandom: targetRandom)
            currentTarget = nextSegment.target
            holdFramesRemaining = nextSegment.holdFrames
        }

        holdFramesRemaining -= 1

        let blend = currentTarget > currentLevel
            ? Self.attackBlend
            : Self.releaseBlend
        currentLevel += (currentTarget - currentLevel) * blend
        return Self.articulatedLevel(currentLevel)
    }

    mutating func reset() {
        currentLevel = 0
        currentTarget = 0
        holdFramesRemaining = 0
    }

    static func articulatedLevel(_ level: Double) -> Double {
        guard level > deadZone else { return 0 }
        let normalized = clamp((level - deadZone) / (targetMax - deadZone))
        return outputMax * pow(normalized, contrastExponent)
    }

    private func segment(for bucket: Double, targetRandom: Double) -> (target: Double, holdFrames: Int) {
        switch bucket {
        case ..<0.24:
            return (0, Self.closedHoldFrames)
        case ..<0.54:
            return (interpolate(0.014, 0.032, targetRandom), Self.softHoldFrames)
        case ..<0.88:
            return (interpolate(0.05, 0.085, targetRandom), Self.openHoldFrames)
        default:
            return (interpolate(0.1, Self.targetMax, targetRandom), Self.accentHoldFrames)
        }
    }

    private func interpolate(_ minValue: Double, _ maxValue: Double, _ amount: Double) -> Double {
        minValue + (maxValue - minValue) * Self.clamp(amount)
    }

    private static func clamp(_ value: Double) -> Double {
        Swift.max(0, Swift.min(1, value))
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

        guard let voiceID = params?.voiceID, voiceID.isEmpty == false else {
            throw AppError(code: .tts(.voiceNotSelected))
        }

        let paused = self.isPaused
        let playback = try await MainActor.run { () throws -> AppleSynthPlayback in
            let utterance = AVSpeechUtterance(string: text)
            guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else {
                throw AppError(
                    code: .tts(.voiceUnavailable),
                    details: AppErrorDetails([
                        "provider_error": "tts_voice_unavailable",
                        "voice_id": voiceID
                    ])
                )
            }
            utterance.voice = voice
            if let rate = params?.rate {
                utterance.rate = max(0.0, min(rate, 1.0)) * AVSpeechUtteranceDefaultSpeechRate
            }
            if let pitch = params?.pitch {
                utterance.pitchMultiplier = max(0.5, min(pitch, 2.0))
            }
            if let volume = params?.volume {
                utterance.volume = max(0.0, min(volume, 1.0))
            }

            let synthesizer = AVSpeechSynthesizer()
            let playback = AppleSynthPlayback(
                synthesizer: synthesizer
            )
            playback.play(utterance: utterance)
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
        isPaused = false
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
        isPaused = false
    }

    private func emit(
        _ event: TtsPlaybackStreamEvent,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void
    ) {
        onEvent(event)
    }
}
