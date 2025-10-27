import AVFoundation
import Foundation
import Logging

final actor AppleTtsCapability: TtsCapability {
    struct SpeechService: Sendable {
        var listVoices: @Sendable () async throws -> [TTSVoice]
        var startSynthesis: @Sendable (_ request: TtsSynthesisRequest) async throws -> Void
        var cancelSynthesis: @Sendable (_ id: UUID) async -> Void

        init(
            listVoices: @escaping @Sendable () async throws -> [TTSVoice],
            startSynthesis: @escaping @Sendable (_ request: TtsSynthesisRequest) async throws -> Void,
            cancelSynthesis: @escaping @Sendable (_ id: UUID) async -> Void
        ) {
            self.listVoices = listVoices
            self.startSynthesis = startSynthesis
            self.cancelSynthesis = cancelSynthesis
        }
    }

    private let descriptor: ProviderDescriptor
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Capabilities.AppleTtsCapability")
    private let service: SpeechService

    private var continuation: AsyncStream<TtsSessionEvent>.Continuation?
    private var continuationIdentifier: ObjectIdentifier?
    private var hasEmittedConnected = false
    private var pendingEvents: [TtsSessionEvent] = []

    init(
        descriptor: ProviderDescriptor,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: SpeechService = .live
    ) {
        self.descriptor = descriptor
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

private extension AppleTtsCapability {
    func performListVoices(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        do {
            let voices = try await service.listVoices()
            let event = TtsVoiceListResponseEvent(requestID: request.requestID, voices: voices)
            emit(.voiceListResponse(event))
        } catch {
            logger.error(
                "Failed to list Apple TTS voices",
                metadata: [
                    "providerKind": .string(descriptor.kind.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
            throw error
        }
    }

    func performStartSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        let resolvedRequest = resolveRequestForSynthesis(request)
        do {
            try await service.startSynthesis(resolvedRequest)
        } catch {
            logger.error(
                "Failed to start synthesis",
                metadata: [
                    "providerKind": .string(descriptor.kind.rawValue),
                    "error": .string(String(describing: error)),
                    "synthesisID": .string(request.synthesisID.uuidString)
                ]
            )
            throw error
        }
    }

    func performCancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        await service.cancelSynthesis(cancellation.synthesisID)
    }

    func install(continuation: AsyncStream<TtsSessionEvent>.Continuation) {
        let identifier = ObjectIdentifier(continuation)
        continuationIdentifier = identifier
        self.continuation = continuation
        continuation.onTermination = { [weak self, identifier] _ in
            Task<Void, Never> { [weak self] in
                await self?.handleTermination(for: identifier)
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

    func emit(_ event: TtsSessionEvent) {
        if let continuation {
            continuation.yield(event)
            return
        }

        pendingEvents.append(event)
        if pendingEvents.count > eventBufferLimit {
            pendingEvents.removeFirst(pendingEvents.count - eventBufferLimit)
        }
    }

    func handleTermination(for identifier: ObjectIdentifier) {
        guard identifier == continuationIdentifier else { return }
        continuation = nil
        continuationIdentifier = nil
        hasEmittedConnected = false
        pendingEvents.removeAll(keepingCapacity: true)
    }

    func resolveRequestForSynthesis(_ request: TtsSynthesisRequest) -> TtsSynthesisRequest {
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
}

extension AppleTtsCapability.SpeechService {
    static var live: Self {
        Self(
            listVoices: {
                await AppleTTSVoiceCatalog.shared.load(forceRefresh: false)
            },
            startSynthesis: { request in
                try await AppleTtsPlaybackRegistry.shared.start(
                    id: request.synthesisID,
                    text: request.text,
                    params: request.params
                )
            },
            cancelSynthesis: { synthesisID in
                await AppleTtsPlaybackRegistry.shared.cancel(id: synthesisID)
            }
        )
    }
}

private actor AppleTtsPlaybackRegistry {
    static let shared = AppleTtsPlaybackRegistry()

    private struct PlaybackEntry: @unchecked Sendable {
        let playback: AppleSynthPlayback
    }

    private var playbacks: [UUID: PlaybackEntry] = [:]

    func start(id: UUID, text: String, params: TTSParams?) async throws {
        if let existing = playbacks.removeValue(forKey: id) {
            await MainActor.run {
                existing.playback.stop()
            }
        }

        let playback = try await MainActor.run { () throws -> AppleSynthPlayback in
            let utterance = AVSpeechUtterance(string: text)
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

            let synthesizer = AVSpeechSynthesizer()
            let playback = AppleSynthPlayback(synthesizer: synthesizer)
            synthesizer.speak(utterance)
            return playback
        }

        playbacks[id] = PlaybackEntry(playback: playback)
    }

    func cancel(id: UUID) async {
        guard let entry = playbacks.removeValue(forKey: id) else { return }
        await MainActor.run {
            entry.playback.stop()
        }
    }
}
