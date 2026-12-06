import Dependencies
import Foundation
import Logging
import IssueReporting

struct TextToSpeechClient: Sendable {
    var prepare: @Sendable (_ providerID: UUID?, _ resourceID: String?, _ params: TTSParams?) async throws -> Void
    var speak: @Sendable (_ text: String) async throws -> AsyncStream<TextToSpeechEvent>
    var stop: @Sendable () async -> Void
    var playbackStateStream: @Sendable () -> AsyncStream<TtsPlaybackState>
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
        return Self(
            prepare: { providerID, resourceID, params in
                try await capabilitySessions.withTtsSession { session, _ in
                    try await session.prepareSelection(
                        providerID: providerID,
                        resourceID: resourceID,
                        params: params
                    )
                }
            },
            speak: { text in
                try await capabilitySessions.withTtsSessionValue { session, _ in
                    try await session.startPlayback(
                        text: text,
                        languageCode: defaults.getString(.languageCode)?.nonEmpty
                            ?? AppSettingsFeature.defaultLanguageCode()
                    )
                }
            },
            stop: {
                do {
                    try await capabilitySessions.withTtsSession { session, _ in
                        try await session.stopPlayback()
                    }
                } catch is CancellationError {
                } catch {
                    logger.debug(
                        "TTS stop failed",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
            },
            playbackStateStream: {
                makePlaybackStateStream(
                    capabilitySessions: capabilitySessions,
                    logger: logger
                )
            },
            amplitudeStream: {
                makeAmplitudeStream(
                    capabilitySessions: capabilitySessions,
                    logger: logger
                )
            },
            setPaused: { isPaused in
                do {
                    try await capabilitySessions.withTtsSession { session, _ in
                        try await session.setOutputPaused(isPaused)
                    }
                } catch is CancellationError {
                } catch {
                    logger.debug(
                        "Failed to update TTS pause state",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
            },
            supportsPause: {
                await capabilitySessions.ttsSupportsPause()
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
        playbackStateStream: @escaping @Sendable () -> AsyncStream<TtsPlaybackState> = {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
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
            playbackStateStream: playbackStateStream,
            amplitudeStream: amplitudeStream,
            setPaused: setPaused,
            supportsPause: supportsPause
        )
    }

    static let noop = Self(
        prepare: { _, _, _ in },
        speak: { _ in AsyncStream { $0.finish() } },
        stop: {},
        playbackStateStream: { AsyncStream { $0.finish() } },
        amplitudeStream: { AsyncStream { $0.finish() } },
        setPaused: { _ in },
        supportsPause: { true }
    )

    static let unimplemented = Self(
        prepare: { _, _, _ in
            reportIssue("TextToSpeechClient.prepare is unimplemented")
        },
        speak: { _ in
            reportIssue("TextToSpeechClient.speak is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        stop: {
            reportIssue("TextToSpeechClient.stop is unimplemented")
        },
        playbackStateStream: {
            reportIssue("TextToSpeechClient.playbackStateStream is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        amplitudeStream: {
            reportIssue("TextToSpeechClient.amplitudeStream is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        },
        setPaused: { _ in
            reportIssue("TextToSpeechClient.setPaused is unimplemented")
        },
        supportsPause: {
            reportIssue("TextToSpeechClient.supportsPause is unimplemented")
            return false
        }
    )
}

private func makeAmplitudeStream(
    capabilitySessions: CapabilitySessionsClient,
    logger: Logger
) -> AsyncStream<Double> {
    AsyncStream(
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
            } catch is CancellationError {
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

private func makePlaybackStateStream(
    capabilitySessions: CapabilitySessionsClient,
    logger: Logger
) -> AsyncStream<TtsPlaybackState> {
    AsyncStream(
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
                        guard case let .playbackStateChanged(playbackState) = event else { continue }
                        continuation.yield(playbackState)
                    }
                }
            } catch is CancellationError {
            } catch {
                logger.debug(
                    "Playback state stream ended with error",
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
