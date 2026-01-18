@preconcurrency import AVFoundation
import struct os.OSAllocatedUnfairLock
import Dependencies
import Logging
import WhisperKit
import XCTestDynamicOverlay

typealias AppLogger = Logger

struct WhisperTranscriberClient: Sendable {
    enum AudioInputEvent: Sendable, Equatable {
        case available
        case unavailable
    }

    var startRecording: @Sendable (_ configuration: Configuration) async throws -> AsyncStream<TranscriptionEvent>
    var stopRecording: @Sendable () async -> Void
    var pauseRecording: @Sendable () async -> Void
    var resumeRecording: @Sendable () async throws -> Void
    var audioInputEvents: @Sendable () async -> AsyncStream<AudioInputEvent>
}

final class AudioInputSuppression: @unchecked Sendable {
    static let shared = AudioInputSuppression()
    private let lock = OSAllocatedUnfairLock(initialState: false)

    func setSuppressed(_ suppressed: Bool) {
        lock.withLock { value in
            value = suppressed
        }
    }

    func isSuppressed() -> Bool {
        lock.withLock { value in
            value
        }
    }
}

final class SuppressingAudioProcessor: AudioProcessor, @unchecked Sendable {
    override func shouldAcceptBuffer(_ buffer: AVAudioPCMBuffer) -> Bool {
        return AudioInputSuppression.shared.isSuppressed() == false
    }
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
            audioInputEvents: {
                await runtime.audioInputEvents()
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
        audioInputEvents: @escaping @Sendable () async -> AsyncStream<AudioInputEvent> = {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
    ) -> Self {
        Self(
            startRecording: startRecording,
            stopRecording: stopRecording,
            pauseRecording: pauseRecording,
            resumeRecording: resumeRecording,
            audioInputEvents: audioInputEvents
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
        audioInputEvents: {
            XCTFail("WhisperTranscriberClient.audioInputEvents is unimplemented")
            return AsyncStream { $0.finish() }
        }
    )
}

private final actor WhisperTranscriberRuntime {
    private let logger: AppLogger

    private var languageCode: String?
    private var activeTranscriber: LiveAudioStreamTranscriber?
    private var hasStarted: Bool = false
    private var audioInputContinuationToken: UUID?

    private struct RecordingContext {
        let continuation: AsyncStream<TranscriptionEvent>.Continuation
        var task: Task<Void, Never>
    }
    private var activeContext: RecordingContext?
    private var startWatchdogTask: Task<Void, Never>?
    private let startWatchdogTimeoutNanoseconds: UInt64 = 7_000_000_000
    private var audioInputMonitorTask: Task<Void, Never>?
    private var audioInputContinuation: AsyncStream<WhisperTranscriberClient.AudioInputEvent>.Continuation?
    private var lastAudioInputAvailable: Bool?
    private let audioInputCheckIntervalNanoseconds: UInt64 = 1_000_000_000

    init(logger: AppLogger) {
        self.logger = logger
    }

    deinit {
        audioInputMonitorTask?.cancel()
        audioInputContinuation?.finish()
    }

    func startRecording(configuration: WhisperTranscriberClient.Configuration) async throws -> AsyncStream<
        TranscriptionEvent
    > {
        try Task.checkCancellation()
        await stopRecording()
        let modelID = configuration.modelID
        let modelFolder = configuration.modelFolder
        languageCode = configuration.languageCode

        let config = WhisperKitConfig(
            model: modelID,
            modelFolder: modelFolder.path,
            audioProcessor: SuppressingAudioProcessor(),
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

        // Ensure microphone before model load / prewarm
        try ensureAudioInputAvailable()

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
            self.scheduleStartWatchdog()
        }
    }

    func stopRecording() async {
        cancelStartWatchdog()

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

    func audioInputEvents() -> AsyncStream<WhisperTranscriberClient.AudioInputEvent> {
        AsyncStream { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.setAudioInputContinuation(continuation)
            }
        }
    }

    private func ensureAudioInputAvailable() throws {
        #if os(macOS)
            let availableInputs = AudioProcessor.getAudioDevices()
            guard availableInputs.isEmpty == false else {
                logger.error("No audio input devices detected")
                throw CapabilityError(code: .microphoneUnavailable)
            }
            logger.info("Audio inputs", metadata: ["inputs": .string(describeInputs(availableInputs))])
        #endif
    }

    private func setAudioInputContinuation(
        _ continuation: AsyncStream<WhisperTranscriberClient.AudioInputEvent>.Continuation
    ) {
        let token = UUID()
        audioInputContinuation?.finish()
        audioInputContinuation = continuation
        audioInputContinuationToken = token
        continuation.onTermination = { [weak self] _ in
            Task<Void, Never> { [weak self] in
                await self?.clearAudioInputContinuation(token: token)
            }
        }
        let hasInput = checkAudioInputAvailable()
        lastAudioInputAvailable = hasInput
        let event: WhisperTranscriberClient.AudioInputEvent = hasInput ? .available : .unavailable
        continuation.yield(event)
        startAudioInputMonitorIfNeeded()
    }

    private func clearAudioInputContinuation(token: UUID) {
        guard audioInputContinuationToken == token else { return }
        audioInputContinuation = nil
        audioInputContinuationToken = nil
        audioInputMonitorTask?.cancel()
        audioInputMonitorTask = nil
        lastAudioInputAvailable = nil
    }

    private func startAudioInputMonitorIfNeeded() {
        guard audioInputMonitorTask == nil else { return }
        audioInputMonitorTask = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.monitorAudioInputAvailability()
        }
    }

    private func monitorAudioInputAvailability() async {
        while Task.isCancelled == false {
            let hasInput = checkAudioInputAvailable()
            if lastAudioInputAvailable != hasInput {
                lastAudioInputAvailable = hasInput
                let event: WhisperTranscriberClient.AudioInputEvent = hasInput ? .available : .unavailable
                audioInputContinuation?.yield(event)
            }
            do {
                try await Task.sleep(nanoseconds: audioInputCheckIntervalNanoseconds)
            } catch {
                return
            }
        }
    }

    private func checkAudioInputAvailable() -> Bool {
        #if os(iOS)
            return AVAudioSession.sharedInstance().currentRoute.inputs.isEmpty == false
        #else
            return AudioProcessor.getAudioDevices().isEmpty == false
        #endif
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

    private func describeInputs(_ inputs: [AudioDevice]) -> String {
        inputs.map { "\($0.name):\($0.id)" }.joined(separator: ", ")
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

    private func scheduleStartWatchdog() {
        startWatchdogTask?.cancel()
        startWatchdogTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: startWatchdogTimeoutNanoseconds)
            await self.handleStartWatchdog()
        }
    }

    private func cancelStartWatchdog() {
        startWatchdogTask?.cancel()
        startWatchdogTask = nil
    }

    private func handleStartWatchdog() async {
        guard let context = activeContext, hasStarted == false else { return }
        logger.error("Microphone stream failed to start")
        let error = CapabilityError(code: .microphoneInputSilent)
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
                cancelStartWatchdog()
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
        case .microphoneDisconnected:
            code = .microphoneUnavailable
        case .microphoneInputSilent:
            code = .microphoneInputSilent
        case .streamingLoopFailed, .chunkTranscriptionFailed, .startFailed:
            code = .internalTranscriptionError
        }
        self.init(code: code, message: error.message, details: error.details)
    }
}
