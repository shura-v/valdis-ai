import AVFoundation
import Dependencies
import Foundation
import Logging
@preconcurrency import WhisperKit
import XCTestDynamicOverlay

typealias AppLogger = Logger

struct WhisperTranscriberClient: Sendable {
    var startRecording: @Sendable (_ configuration: Configuration) async throws -> AsyncStream<TranscriptionEvent>
    var stopRecording: @Sendable () async -> Void
    var pauseRecording: @Sendable () async -> Void
    var resumeRecording: @Sendable () async throws -> Void
    var setInputSuppressed: @Sendable (_ isSuppressed: Bool) async -> Void
}

extension WhisperTranscriberClient {
    struct Configuration: Equatable, Sendable {
        var modelID: String
        var languageCode: String?
        var modelFolder: URL
    }
}

extension WhisperTranscriberClient {
    static func live(
        logger: AppLogger = AppLogger(label: "Dependencies.WhisperTranscriber")
    ) -> Self {
        let runtime = WhisperTranscriberRuntime(logger: logger)
        return Self(
            startRecording: { configuration in
                try await runtime.startRecording(configuration: configuration)
            },
            stopRecording: {
                await runtime.stopRecording()
            },
            pauseRecording: {
                await runtime.pauseRecording()
            },
            resumeRecording: {
                try await runtime.resumeRecording()
            },
            setInputSuppressed: { isSuppressed in
                await runtime.setInputSuppressed(isSuppressed)
            }
        )
    }

    static func test(
        startRecording:
            @escaping @Sendable (_ configuration: Configuration) async throws -> AsyncStream<TranscriptionEvent> = {
                _ in
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
        stopRecording: @escaping @Sendable () async -> Void = {},
        pauseRecording: @escaping @Sendable () async -> Void = {},
        resumeRecording: @escaping @Sendable () async throws -> Void = {},
        setInputSuppressed: @escaping @Sendable (_ isSuppressed: Bool) async -> Void = { _ in }
    ) -> Self {
        Self(
            startRecording: startRecording,
            stopRecording: stopRecording,
            pauseRecording: pauseRecording,
            resumeRecording: resumeRecording,
            setInputSuppressed: setInputSuppressed
        )
    }

    static let unimplemented = Self(
        startRecording: { _ in
            XCTFail("WhisperTranscriberClient.startRecording is unimplemented")
            return AsyncStream { $0.finish() }
        },
        stopRecording: {
            XCTFail("WhisperTranscriberClient.stopRecording is unimplemented")
        },
        pauseRecording: {
            XCTFail("WhisperTranscriberClient.pauseRecording is unimplemented")
        },
        resumeRecording: {
            XCTFail("WhisperTranscriberClient.resumeRecording is unimplemented")
        },
        setInputSuppressed: { _ in
            XCTFail("WhisperTranscriberClient.setInputSuppressed is unimplemented")
        }
    )
}

private final actor WhisperTranscriberRuntime {
    private let logger: AppLogger

    private var languageCode: String?
    private var activeTranscriber: LiveAudioStreamTranscriber?
    private var hasStarted: Bool = false
    private var activeAudioProcessor: AudioProcessor?
    private var isInputSuppressed = false
    private struct RecordingContext {
        let continuation: AsyncStream<TranscriptionEvent>.Continuation
        var task: Task<Void, Never>
    }
    private var activeContext: RecordingContext?

    init(logger: AppLogger) {
        self.logger = logger
    }

    deinit {
    }

    func startRecording(configuration: WhisperTranscriberClient.Configuration) async throws -> AsyncStream<
        TranscriptionEvent
    > {
        try Task.checkCancellation()
        await stopRecording()
        let modelID = configuration.modelID
        let modelFolder = configuration.modelFolder
        languageCode = configuration.languageCode

        let audioProcessor = AudioProcessor()
        audioProcessor.setInputSuppressed(isInputSuppressed)
        activeAudioProcessor = audioProcessor
        logger.debug(
            "SUPPRESS activeAudioProcessor assigned",
            metadata: [
                "id": "\(ObjectIdentifier(audioProcessor))",
                "suppressed": "\(isInputSuppressed)"
            ]
        )
        let config = WhisperKitConfig(
            model: modelID,
            modelFolder: modelFolder.path,
            audioProcessor: audioProcessor,
            verbose: true,
            logLevel: .info,
            prewarm: false,
            load: true,
            download: false
        )

        let kit = try await WhisperKit(config)
        try Task.checkCancellation()
        activeTranscriber = nil
        guard let tokenizer = kit.tokenizer else {
            throw CapabilityError(code: .tokenizerUnavailable)
        }

        // Create our live transcriber
        let transcriber = LiveAudioStreamTranscriber(
            audioEncoder: kit.audioEncoder,
            featureExtractor: kit.featureExtractor,
            segmentSeeker: kit.segmentSeeker,
            textDecoder: kit.textDecoder,
            tokenizer: tokenizer,
            audioProcessor: kit.audioProcessor,
            decodingOptions: decodingOptions(),
            eventHandler: { [weak self] event in
                guard let self else { return }
                Task {
                    await self.handleTranscriberEvent(event: event)
                }
            }
        )
        self.activeTranscriber = transcriber

        return AsyncStream<TranscriptionEvent> { continuation in
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.stopRecording()
                }
            }
            self.hasStarted = false
            self.activeContext = RecordingContext(
                continuation: continuation,
                task: Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await transcriber.startStreamTranscription()
                    } catch is CancellationError {} catch {
                        await self.emitError(
                            CapabilityError(code: .internalTranscriptionError)
                        )
                    }
                    await self.stopRecording()
                },
            )
        }
    }

    func stopRecording() async {
        if let context = activeContext {
            context.task.cancel()
            context.continuation.yield(.finished)
            context.continuation.finish()
            activeContext = nil
        }

        if let transcriber = activeTranscriber {
            await transcriber.stopStreamTranscription()
            activeTranscriber = nil
        }
        if let activeAudioProcessor {
            logger.debug(
                "SUPPRESS activeAudioProcessor cleared",
                metadata: ["id": "\(ObjectIdentifier(activeAudioProcessor))"]
            )
        } else {
            logger.debug("SUPPRESS activeAudioProcessor cleared (nil)")
        }
        activeAudioProcessor = nil

        #if os(iOS)
            await resetAudioSession()
        #endif

        languageCode = nil
    }

    func pauseRecording() async {
        guard let transcriber = activeTranscriber else { return }
        await transcriber.pauseStreamTranscription()
    }

    func resumeRecording() async throws {
        guard let transcriber = activeTranscriber else { return }
        try await transcriber.resumeStreamTranscription()
    }

    func setInputSuppressed(_ isSuppressed: Bool) {
        isInputSuppressed = isSuppressed
        if let activeAudioProcessor {
            logger.debug(
                "SUPPRESS setInputSuppressed",
                metadata: [
                    "id": "\(ObjectIdentifier(activeAudioProcessor))",
                    "suppressed": "\(isSuppressed)"
                ]
            )
            activeAudioProcessor.setInputSuppressed(isSuppressed)
        } else {
            logger.debug(
                "SUPPRESS setInputSuppressed (nil)",
                metadata: ["suppressed": "\(isSuppressed)"]
            )
        }
    }

    #if os(iOS)
        private func resetAudioSession() async {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
                try session.setCategory(.soloAmbient, mode: .default, options: [])
                logger.debug("Audio session deactivated after transcription stop")
            } catch {
                logger.warning(
                    "Failed to deactivate audio session after transcription stop",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
    #endif

    private static func ensureModelFolder() -> URL {
        InstallableResource.ensureBaseURL(capability: .stt, providerKind: .whisper)
    }

}

extension WhisperTranscriberRuntime {
    fileprivate func decodingOptions() -> DecodingOptions {
        let options = DecodingOptions(
            // Логи декодинга. true = больше диагностической инфы, на качество не влияет.
            verbose: true,
            // Режим: .transcribe = дословно; .translate = перевод в английский.
            task: .transcribe,
            // Язык. nil = авто; заданный язык обычно уменьшает мусор на шуме.
            language: languageCode,
            // «Смелость» декодинга. Выше = больше фантазии/галлюцинаций, ниже = строже.
            temperature: 0.0,
            // Шаг повышения температуры при фолбэках. Выше = чаще уходит в «фантазию».
            temperatureIncrementOnFallback: 0.0,
            // Сколько раз пытаться «перепридумывать» при плохом сегменте. 0 = без фолбэков.
            temperatureFallbackCount: 0,
            // Авто-детект языка. true полезно при mixed audio, но на шуме может ошибаться.
            detectLanguage: languageCode == nil,
            // Не включать спец-токены в текст (например, служебные маркеры).
            skipSpecialTokens: true,
            // Порог «рандомности» текста. Выше = мягче (больше мусора), ниже = строже.
            compressionRatioThreshold: 1.8,
            // Порог уверенности (avgLogprob). Выше (например -0.8) = строже, ниже (например -1.2) = мягче.
            logProbThreshold: -0.7,
            // Порог «нет речи» (noSpeechProb). Выше = мягче, ниже = строже режет тишину/шум.
            noSpeechThreshold: 0.2
        )
        return options
    }

    fileprivate func emitError(_ error: CapabilityError) async {
        guard let context = activeContext else { return }
        context.continuation.yield(.error(error))
        await stopRecording()
    }

    fileprivate func handleTranscriberEvent(
        event: LiveAudioStreamEvent
    ) async {
        guard let context = activeContext else { return }

        switch event {
        case .started:
            if hasStarted == false {
                hasStarted = true
                activeContext = context
                context.continuation.yield(.started)
            }

        case .transcript(let text):
            activeContext = context
            let snapshot = TranscriptionEvent.Snapshot(
                transcripts: [TranscriptionEvent.Segment(text: text)],
                languageCode: languageCode
            )
            context.continuation.yield(.transcriptedSegments(snapshot))

        case .finished:
            await stopRecording()

        case .error(let liveError):
            let capabilityError = CapabilityError(liveTranscriberError: liveError)
            context.continuation.yield(.error(capabilityError))
            await stopRecording()
        }
    }
}

private enum WhisperTranscriberClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = WhisperTranscriberClient.unimplemented
    static let testValue = WhisperTranscriberClient.unimplemented
    static let previewValue = WhisperTranscriberClient.unimplemented
}

extension DependencyValues {
    var whisperTranscriber: WhisperTranscriberClient {
        get { self[WhisperTranscriberClientKey.self] }
        set { self[WhisperTranscriberClientKey.self] = newValue }
    }
}

extension CapabilityError {
    fileprivate init(liveTranscriberError error: LiveAudioStreamTranscriberError) {
        let code: CapabilityError.Code
        switch error.code {
        case .unknown:
            code = .unknown
        case .microphonePermissionDenied:
            code = .microphonePermissionDenied
        case .microphoneInputSilent:
            code = .microphoneInputSilent
        case .streamingLoopFailed, .chunkTranscriptionFailed, .startFailed:
            code = .internalTranscriptionError
        }
        self.init(code: code, message: error.message, details: error.details)
    }
}
