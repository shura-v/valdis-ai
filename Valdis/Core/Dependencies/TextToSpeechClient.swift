import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct TextToSpeechClient: Sendable {
    var prepare: @Sendable (_ providerID: UUID?, _ voiceID: String?) async throws -> Void
    var speak: @Sendable (_ text: String) async throws -> AsyncStream<TextToSpeechEvent>
    var stop: @Sendable () async -> Void
    var amplitudeStream: @Sendable () -> AsyncStream<Double>
    var setPaused: @Sendable (_ isPaused: Bool) async -> Void
}

enum TextToSpeechEvent: Equatable, Sendable {
    case started(UUID)
    case failed(UUID, CapabilityError)
}

extension TextToSpeechClient {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger = Logger(label: "Dependencies.TextToSpeechClient")
    ) -> Self {
        let runtime = TextToSpeechRuntime(
            capabilitySessions: capabilitySessions,
            logger: logger
        )

        return Self(
            prepare: { providerID, voiceID in
                try await runtime.prepare(providerID: providerID, voiceID: voiceID)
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
            }
        )
    }

    static func test(
        prepare: @escaping @Sendable (_ providerID: UUID?, _ voiceID: String?) async throws -> Void = { _, _ in },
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
        setPaused: @escaping @Sendable (_ isPaused: Bool) async -> Void = { _ in }
    ) -> Self {
        Self(
            prepare: prepare,
            speak: speak,
            stop: stop,
            amplitudeStream: amplitudeStream,
            setPaused: setPaused
        )
    }

    static let noop = Self(
        prepare: { _, _ in },
        speak: { _ in AsyncStream { $0.finish() } },
        stop: {},
        amplitudeStream: { AsyncStream { $0.finish() } },
        setPaused: { _ in }
    )

    static let unimplemented = Self(
        prepare: { _, _ in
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
        }
    )
}

private actor TextToSpeechRuntime {
    private struct PreparedSelection: Equatable, Sendable {
        var providerID: UUID
        var voiceID: String
    }

    private let capabilitySessions: CapabilitySessionsClient
    private let logger: Logger

    private var preparedSelection: PreparedSelection?
    private var activeSynthesisID: UUID?
    private var isPaused = false

    init(
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger
    ) {
        self.capabilitySessions = capabilitySessions
        self.logger = logger
    }

    func prepare(providerID: UUID?, voiceID: String?) async throws {
        try Task.checkCancellation()
        guard let providerID else {
            throw CapabilityError(code: .capabilityUnavailable, message: "TTS provider is unavailable.")
        }
        guard let voiceID, voiceID.isEmpty == false else {
            throw CapabilityError(code: .capabilityUnavailable, message: "No TTS voice is selected.")
        }
        _ = try await requireConnectedSession(expectedProviderID: providerID)
        preparedSelection = PreparedSelection(providerID: providerID, voiceID: voiceID)
    }

    func speak(text: String) async throws -> AsyncStream<TextToSpeechEvent> {
        try Task.checkCancellation()
        let preparedSelection = try requirePreparedSelection()
        _ = try await requireConnectedSession(expectedProviderID: preparedSelection.providerID)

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
                    voiceID: preparedSelection.voiceID,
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
}

private extension TextToSpeechRuntime {
    private func requirePreparedSelection() throws -> PreparedSelection {
        guard let preparedSelection else {
            throw CapabilityError(code: .capabilityUnavailable, message: "No TTS voice is selected.")
        }
        return preparedSelection
    }

    private func requireConnectedSession(expectedProviderID: UUID) async throws -> SessionState {
        guard let state = await capabilitySessions.current(.tts) else {
            throw CapabilityError(code: .capabilityUnavailable, message: "TTS session is unavailable.")
        }
        guard state.phase == .connected else {
            throw CapabilityError(code: .capabilityUnavailable, message: "TTS session is not connected.")
        }
        guard let provider = state.provider else {
            throw CapabilityError(code: .capabilityUnavailable, message: "TTS provider is unavailable.")
        }
        guard provider.id == expectedProviderID else {
            throw CapabilityError(code: .capabilityUnavailable, message: "TTS provider does not match the selection.")
        }
        return state
    }

    func startSynthesis(
        synthesisID: UUID,
        text: String,
        voiceID: String,
        expectedProviderID: UUID,
        continuation: AsyncStream<TextToSpeechEvent>.Continuation
    ) async {
        let paused = isPaused
        do {
            try await capabilitySessions.withTtsSession { session, state in
                try validate(sessionState: state, expectedProviderID: expectedProviderID)
                var params = TTSParams()
                params.voiceID = voiceID
                let request = TtsSynthesisRequest(
                    synthesisID: synthesisID,
                    text: text,
                    modelID: voiceID,
                    params: params
                )
                let stream = await session.events()
                if paused {
                    try await session.setOutputPaused(true, synthesisID: synthesisID)
                }
                try await session.startSynthesis(request)
                if let capabilityError = await forwardPlaybackEvents(
                    stream: stream,
                    synthesisID: synthesisID,
                    continuation: continuation
                ) {
                    continuation.yield(.failed(synthesisID, capabilityError))
                }
            }
        } catch {
            let capabilityError = mapToCapabilityError(error)
            logger.warning(
                "TTS synthesis failed",
                metadata: [
                    "synthesisId": .string(synthesisID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            continuation.yield(.failed(synthesisID, capabilityError))
        }

        continuation.finish()
        await finishIfMatches(id: synthesisID)
    }

    func forwardPlaybackEvents(
        stream: AsyncStream<TtsSessionEvent>,
        synthesisID: UUID,
        continuation: AsyncStream<TextToSpeechEvent>.Continuation
    ) async -> CapabilityError? {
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
                return CapabilityError(code: .unknown, message: error.message)
            case let .disconnected(disconnection):
                let message = disconnection.reason ?? "TTS capability disconnected."
                return CapabilityError(code: .capabilityUnavailable, message: message)
            case .amplitude:
                continue
            case .connected, .voiceListResponse:
                continue
            }
        }
        return CapabilityError(
            code: .capabilityUnavailable,
            message: "TTS playback stream ended unexpectedly."
        )
    }

    nonisolated func validate(sessionState: SessionState, expectedProviderID: UUID) throws {
        guard sessionState.phase == .connected else {
            throw CapabilityError(
                code: .capabilityUnavailable,
                message: "TTS session is not connected."
            )
        }
        guard let provider = sessionState.provider else {
            throw CapabilityError(
                code: .capabilityUnavailable,
                message: "TTS provider is unavailable."
            )
        }
        guard provider.id == expectedProviderID else {
            throw CapabilityError(
                code: .capabilityUnavailable,
                message: "TTS provider does not match the selection."
            )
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

    func mapToCapabilityError(_ error: Error) -> CapabilityError {
        if let capabilityError = error as? CapabilityError {
            return capabilityError
        }
        if let appError = error as? AppError {
            if appError.code.isRecoverableSessionIssue
                || appError.code == .provider(.unavailable)
                || appError.code == .provider(.capabilityUnavailable)
            {
                return CapabilityError(
                    code: .capabilityUnavailable,
                    message: appError.userFacingMessage
                )
            }
        }
        return CapabilityError(code: .unknown, message: String(describing: error))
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
