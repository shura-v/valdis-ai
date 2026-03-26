import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct TextToSpeechClient: Sendable {
    var prepare: @Sendable (_ providerID: UUID?, _ resourceID: String?, _ params: TTSParams?) async throws -> Void
    var speak: @Sendable (_ text: String) async throws -> AsyncStream<TextToSpeechEvent>
    var stop: @Sendable () async -> Void
    var amplitudeStream: @Sendable () -> AsyncStream<Double>
    var setPaused: @Sendable (_ isPaused: Bool) async -> Void
    var supportsPause: @Sendable () async -> Bool
}

enum TextToSpeechEvent: Equatable, Sendable {
    case started(UUID)
    case failed(UUID, AppError)
}

extension TextToSpeechClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient = .live(),
        logger: Logger = Logger(label: "Dependencies.TextToSpeechClient")
    ) -> Self {
        let runtime = TextToSpeechRuntime(
            capabilitySessions: capabilitySessions,
            defaults: defaults,
            logger: logger
        )

        return Self(
            prepare: { providerID, resourceID, params in
                try await runtime.prepare(providerID: providerID, resourceID: resourceID, params: params)
            },
            speak: { text in
                try await runtime.speak(text: text)
            },
            stop: {
                await runtime.stop()
            },
            amplitudeStream: {
                runtime.amplitudeStream()
            },
            setPaused: { isPaused in
                await runtime.setPaused(isPaused)
            },
            supportsPause: {
                await runtime.supportsPause()
            }
        )
    }

    static func test(
        prepare: @escaping @Sendable (_ providerID: UUID?, _ resourceID: String?, _ params: TTSParams?) async throws -> Void = { _, _, _ in },
        speak: @escaping @Sendable (_ text: String) async throws -> AsyncStream<TextToSpeechEvent> = { _ in
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        stop: @escaping @Sendable () async -> Void = {},
        amplitudeStream: @escaping @Sendable () -> AsyncStream<Double> = {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        setPaused: @escaping @Sendable (_ isPaused: Bool) async -> Void = { _ in },
        supportsPause: @escaping @Sendable () async -> Bool = { true }
    ) -> Self {
        Self(
            prepare: prepare,
            speak: speak,
            stop: stop,
            amplitudeStream: amplitudeStream,
            setPaused: setPaused,
            supportsPause: supportsPause
        )
    }

    static let noop = Self(
        prepare: { _, _, _ in },
        speak: { _ in AsyncStream { $0.finish() } },
        stop: {},
        amplitudeStream: { AsyncStream { $0.finish() } },
        setPaused: { _ in },
        supportsPause: { true }
    )

    static let unimplemented = Self(
        prepare: { _, _, _ in
            XCTFail("TextToSpeechClient.prepare is unimplemented")
        },
        speak: { _ in
            XCTFail("TextToSpeechClient.speak is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        stop: {
            XCTFail("TextToSpeechClient.stop is unimplemented")
        },
        amplitudeStream: {
            XCTFail("TextToSpeechClient.amplitudeStream is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        setPaused: { _ in
            XCTFail("TextToSpeechClient.setPaused is unimplemented")
        },
        supportsPause: {
            XCTFail("TextToSpeechClient.supportsPause is unimplemented")
            return false
        }
    )
}

private actor TextToSpeechRuntime {
    private struct PreparedSelection: Equatable, Sendable {
        var providerID: UUID
        var modelID: String
        var params: TTSParams
    }

    private let capabilitySessions: CapabilitySessionsClient
    private let defaults: DefaultsClient
    private let logger: Logger

    private var preparedSelection: PreparedSelection?
    private var activeSynthesisID: UUID?
    private var isPaused = false

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        logger: Logger
    ) {
        self.capabilitySessions = capabilitySessions
        self.defaults = defaults
        self.logger = logger
    }

    func prepare(providerID: UUID?, resourceID: String?, params: TTSParams?) async throws {
        try Task.checkCancellation()
        guard let providerID else {
            throw AppError(code: .tts(.selectionMissing))
        }
        guard let modelID = resourceID?.nonEmpty else {
            throw AppError(code: .tts(.selectionMissing))
        }
        guard let params, let voiceID = params.voiceID, voiceID.isEmpty == false else {
            throw AppError(code: .tts(.voiceNotSelected))
        }
        _ = try await requireConnectedSession(expectedProviderID: providerID)
        _ = voiceID
        preparedSelection = PreparedSelection(providerID: providerID, modelID: modelID, params: params)
    }

    func speak(text: String) async throws -> AsyncStream<TextToSpeechEvent> {
        try Task.checkCancellation()
        let preparedSelection = try requirePreparedSelection()
        _ = try await requireConnectedSession(expectedProviderID: preparedSelection.providerID)

        if let activeSynthesisID {
            isPaused = false
            await cancel(synthesisID: activeSynthesisID)
        }
        let synthesisID = UUID()
        activeSynthesisID = synthesisID

        return AsyncStream { continuation in
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.cancelIfMatches(id: synthesisID)
                }
            }

            Task { [weak self] in
                guard let self else { return }
                await self.startSynthesis(
                    synthesisID: synthesisID,
                    text: text,
                    modelID: preparedSelection.modelID,
                    params: preparedSelection.params,
                    expectedProviderID: preparedSelection.providerID,
                    continuation: continuation
                )
            }
        }
    }

    func stop() async {
        let synthesisID = activeSynthesisID
        activeSynthesisID = nil
        isPaused = false
        guard let synthesisID else { return }
        await cancel(synthesisID: synthesisID)
    }

    nonisolated func amplitudeStream() -> AsyncStream<Double> {
        let capabilitySessions = capabilitySessions
        let logger = logger

        return AsyncStream(
            bufferingPolicy: .bufferingNewest(SessionPolicy().eventBufferLimit)
        ) { continuation in
            let task = Task {
                do {
                    try await capabilitySessions.withTtsSession { session, state in
                        guard state.phase == .connected else {
                            return
                        }

                        let stream = await session.events()
                        var iterator = stream.makeAsyncIterator()

                        while let event = await iterator.next() {
                            guard Task.isCancelled == false else { break }
                            guard case let .amplitude(level) = event else { continue }
                            continuation.yield(level)
                        }
                    }
                } catch {
                    logger.debug(
                        "Amplitude stream ended with error",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }

                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func setPaused(_ paused: Bool) async {
        isPaused = paused
        guard let synthesisID = activeSynthesisID else { return }
        await updatePauseState(synthesisID: synthesisID, paused: paused)
    }

    func supportsPause() async -> Bool {
        await capabilitySessions.ttsSupportsPause()
    }
}

private extension TextToSpeechRuntime {
    private func requirePreparedSelection() throws -> PreparedSelection {
        guard let preparedSelection else {
            throw AppError(code: .tts(.voiceNotSelected))
        }
        return preparedSelection
    }

    private func requireConnectedSession(expectedProviderID: UUID) async throws -> SessionState {
        guard let state = await capabilitySessions.current(.tts) else {
            throw AppError(code: .session(.unavailable(.tts)))
        }
        guard state.phase == .connected else {
            throw AppError(code: .session(.notConnected(.tts)))
        }
        guard let provider = state.provider else {
            throw AppError(code: .session(.unavailable(.tts)))
        }
        guard provider.id == expectedProviderID else {
            throw AppError(code: .session(.providerChanged(.tts)))
        }
        return state
    }

    func startSynthesis(
        synthesisID: UUID,
        text: String,
        modelID: String,
        params: TTSParams,
        expectedProviderID: UUID,
        continuation: AsyncStream<TextToSpeechEvent>.Continuation
    ) async {
        let paused = isPaused
        do {
            try await capabilitySessions.withTtsSession { session, state in
                try validate(sessionState: state, expectedProviderID: expectedProviderID)
                let request = TtsSynthesisRequest(
                    synthesisID: synthesisID,
                    text: text,
                    modelID: modelID,
                    languageCode: defaults.getString(.languageCode)?.nonEmpty ?? AppSettingsFeature.defaultLanguageCode(),
                    params: params
                )
                let stream = await session.events()
                if paused {
                    try await session.setOutputPaused(true, synthesisID: synthesisID)
                }
                try await session.startSynthesis(request)
                if let appError = await forwardPlaybackEvents(
                    stream: stream,
                    synthesisID: synthesisID,
                    continuation: continuation
                ) {
                    continuation.yield(.failed(synthesisID, appError))
                }
            }
        } catch {
            let appError = mapToAppError(error)
            logger.warning(
                "TTS synthesis failed",
                metadata: [
                    "synthesisId": .string(synthesisID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            continuation.yield(.failed(synthesisID, appError))
        }

        continuation.finish()
        await finishIfMatches(id: synthesisID)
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
            case .connected, .voiceListResponse:
                continue
            }
        }
        return AppError(
            code: .tts(.playbackEndedEarly),
            details: AppErrorDetails([
                "provider_error": "tts_stream_ended_early"
            ])
        )
    }

    nonisolated func validate(sessionState: SessionState, expectedProviderID: UUID) throws {
        guard sessionState.phase == .connected else {
            throw AppError(code: .session(.notConnected(.tts)))
        }
        guard let provider = sessionState.provider else {
            throw AppError(code: .session(.unavailable(.tts)))
        }
        guard provider.id == expectedProviderID else {
            throw AppError(code: .session(.providerChanged(.tts)))
        }
    }

    func cancelIfMatches(id: UUID) async {
        guard activeSynthesisID == id else { return }
        activeSynthesisID = nil
        isPaused = false
        await cancel(synthesisID: id)
    }

    func cancel(synthesisID: UUID) async {
        do {
            try await capabilitySessions.withTtsSession { session, _ in
                try await session.cancelSynthesis(
                    TtsSynthesisCancellation(synthesisID: synthesisID)
                )
            }
        } catch {
            logger.debug(
                "TTS cancel failed",
                metadata: [
                    "synthesisId": .string(synthesisID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func updatePauseState(synthesisID: UUID, paused: Bool) async {
        do {
            try await capabilitySessions.withTtsSession { session, _ in
                try await session.setOutputPaused(paused, synthesisID: synthesisID)
            }
        } catch {
            logger.debug(
                "Failed to update TTS pause state",
                metadata: [
                    "synthesisId": .string(synthesisID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func finishIfMatches(id: UUID) async {
        guard activeSynthesisID == id else { return }
        activeSynthesisID = nil
        isPaused = false
    }

    func mapToAppError(_ error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        return AppError.from(error)
    }
}

private enum TextToSpeechClientKey: DependencyKey {
    static let liveValue = TextToSpeechClient.unimplemented
    static let testValue = TextToSpeechClient.unimplemented
    static let previewValue = TextToSpeechClient.unimplemented
}

extension DependencyValues {
    var textToSpeech: TextToSpeechClient {
        get { self[TextToSpeechClientKey.self] }
        set { self[TextToSpeechClientKey.self] = newValue }
    }
}
