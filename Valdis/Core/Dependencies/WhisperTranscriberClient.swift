import AVFoundation
import Dependencies
import Logging
@preconcurrency import WhisperKit
import XCTestDynamicOverlay

struct WhisperTranscriberClient: Sendable {
    var prepare: @Sendable (_ configuration: Configuration) async throws -> Void
    var startRecording: @Sendable () async throws -> AsyncStream<TranscriptionEvent>
    var stopRecording: @Sendable () async -> Void
    var reset: @Sendable () async -> Void
}

extension WhisperTranscriberClient {
    struct Configuration: Equatable, Sendable {
        var modelID: String
        var languageCode: String?
        var modelFolder: URL
    }

    struct AudioBuffer: Equatable, Sendable {
        var samples: [Float]
        var sampleRate: Double
    }
}

extension WhisperTranscriberClient {
    enum WhisperTranscriberError: Swift.Error, Equatable, Sendable {
        case invalidModelSelection
        case microphonePermissionDenied
        case microphoneUnavailable
        case notPrepared
        case recordingAlreadyRunning
        case tokenizerUnavailable
        case unsupportedSampleRate(Double)
    }

    static func live(
        logger: Logger = Logger(label: "Dependencies.WhisperTranscriber")
    ) -> Self {
        let runtime = WhisperTranscriberRuntime(logger: logger)
        return Self(
            prepare: { configuration in
                try await runtime.prepare(configuration: configuration)
            },
            startRecording: {
                try await runtime.startRecording()
            },
            stopRecording: {
                await runtime.stopRecording()
            },
            reset: {
                await runtime.reset()
            }
        )
    }

    static func test(
        prepare: @escaping @Sendable (_ configuration: Configuration) async throws -> Void = { _ in },
        startRecording: @escaping @Sendable () async throws -> AsyncStream<TranscriptionEvent> = {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        stopRecording: @escaping @Sendable () async -> Void = {},
        reset: @escaping @Sendable () async -> Void = {}
    ) -> Self {
        Self(
            prepare: prepare,
            startRecording: startRecording,
            stopRecording: stopRecording,
            reset: reset
        )
    }

    static let unimplemented = Self(
        prepare: { _ in
            XCTFail("WhisperTranscriberClient.prepare is unimplemented")
        },
        startRecording: {
            XCTFail("WhisperTranscriberClient.startRecording is unimplemented")
            return AsyncStream { $0.finish() }
        },
        stopRecording: {
            XCTFail("WhisperTranscriberClient.stopRecording is unimplemented")
        },
        reset: {
            XCTFail("WhisperTranscriberClient.reset is unimplemented")
        }
    )
}

extension WhisperTranscriberClient {
}

private final actor WhisperTranscriberRuntime {
    private let logger: Logger

    private var kit: WhisperKit?
    private var languageCode: String?
    private var transcriber: LiveAudioStreamTranscriber?

    private struct RecordingContext {
        let id: UUID
        var transcriber: LiveAudioStreamTranscriber
        let continuation: AsyncStream<TranscriptionEvent>.Continuation
        var task: Task<Void, Never>?
        var hasStarted: Bool
        var nextSegmentID: Int
    }
    private var contexts: [UUID: RecordingContext] = [:]
    private var activeContextID: UUID?
    private var currentConfiguration: WhisperTranscriberClient.Configuration?
    private var startWatchdogTask: Task<Void, Never>?
    private let startWatchdogTimeoutNanoseconds: UInt64 = 7_000_000_000

    init(logger: Logger) {
        self.logger = logger
        Task.detached { [weak self] in
            let center = NotificationCenter.default
            for await _ in center.notifications(named: .AVAudioEngineConfigurationChange) {
                guard let self else { return }
                await self.handleAudioEngineConfigChange()
            }
        }
    }

    func prepare(configuration: WhisperTranscriberClient.Configuration) async throws {
        if let currentConfiguration, currentConfiguration == configuration, kit != nil {
            return
        }
        await stopRecording()
        let modelID = configuration.modelID
        let modelFolder = configuration.modelFolder
        kit = nil
        languageCode = configuration.languageCode

        let config = WhisperKitConfig(
            model: modelID,
            modelFolder: modelFolder.path,
            audioProcessor: WhisperAudioProcessor(),
            verbose: true,
            logLevel: .info,
            prewarm: false,
            load: true,
            download: false,
        )
        let runtime = try await WhisperKit(config)

        kit = runtime
        currentConfiguration = configuration
        transcriber = nil
    }

    func startRecording() async throws -> AsyncStream<TranscriptionEvent> {
        guard let kit else {
            throw WhisperTranscriberClient.WhisperTranscriberError.notPrepared
        }
        guard activeContextID == nil else {
            throw WhisperTranscriberClient.WhisperTranscriberError.recordingAlreadyRunning
        }
        guard let tokenizer = kit.tokenizer else {
            throw WhisperTranscriberClient.WhisperTranscriberError.tokenizerUnavailable
        }
        try ensureAudioInputAvailable()

        let streamID = UUID()

        let transcriber = try makeTranscriber(
            streamID: streamID,
            tokenizer: tokenizer
        )
        let stream = AsyncStream<TranscriptionEvent> { continuation in
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task {
                    await self.stopRecording(targetID: streamID)
                }
            }
        self.contexts[streamID] = RecordingContext(
            id: streamID,
            transcriber: transcriber,
            continuation: continuation,
            task: nil,
            hasStarted: false,
            nextSegmentID: 0
        )
            self.activeContextID = streamID
            let task = Task { [weak self] in
                guard let self else { return }
                var didStart = false
                do {
                    try await transcriber.startStreamTranscription()
                    didStart = true
                } catch is CancellationError {
                    self.logger.debug("Recording task cancelled")
                } catch {
                    self.logger.error(
                        "Streaming transcription failed",
                        metadata: ["error": "\(error)"]
                    )
                    await self.emitError("Unable to start transcription.", streamID: streamID)
                    await self.resetTranscriberAfterFailure(streamID: streamID)
                }
                if didStart == false {
                    await self.emitError("Unable to start transcription.", streamID: streamID)
                }
                await self.finishContext(id: streamID)
            }
            self.updateContext(streamID) { context in
                context.task = task
            }
            self.scheduleStartWatchdog(for: streamID)
        }

        return stream
    }

    func stopRecording(targetID: UUID? = nil) async {
        let streamID = targetID ?? activeContextID
        guard let streamID, let context = contexts[streamID] else { return }
        if activeContextID == streamID {
            activeContextID = nil
        }
        // `.started` is UI-only; we always tear down the transcriber so warmup cancels release the mic.
        let metadata: Logger.Metadata = ["streamId": .string(streamID.uuidString)]
        if context.hasStarted {
            logger.info("Stopping audio transcriber", metadata: metadata)
        } else {
            logger.debug("Stopping warmup audio transcriber", metadata: metadata)
        }
        await context.transcriber.stopStreamTranscription()
        context.task?.cancel()
        await context.task?.value
        await finishContext(id: streamID)
    }

    func reset() async {
        await stopRecording()
        kit = nil
        languageCode = nil
    }

    private func resetTranscriberAfterFailure(streamID: UUID) {
        guard activeContextID == streamID || contexts.isEmpty else { return }
        logger.debug(
            "Resetting audio transcriber after failure",
            metadata: ["streamId": .string(streamID.uuidString)]
        )
        transcriber = nil
        if activeContextID == streamID {
            activeContextID = nil
        }
    }

    private func ensureAudioInputAvailable() throws {
        #if os(macOS)
            let availableInputs = AudioProcessor.getAudioDevices()
            guard availableInputs.isEmpty == false else {
                logger.error("No audio input devices detected")
                throw WhisperTranscriberClient.WhisperTranscriberError.microphoneUnavailable
            }
            logger.info("Audio inputs", metadata: ["inputs": .string(describeInputs(availableInputs))])
        #endif
    }

    private func makeTranscriber(
        streamID: UUID,
        tokenizer: any WhisperTokenizer
    ) throws -> LiveAudioStreamTranscriber {
        guard let kit else {
            throw WhisperTranscriberClient.WhisperTranscriberError.notPrepared
        }
        let eventHandler: LiveAudioStreamTranscriberCallback = { [weak self] event in
            guard let self else { return }
            Task {
                await self.handleTranscriberEvent(contextID: streamID, event: event)
            }
        }
        let created = LiveAudioStreamTranscriber(
            audioEncoder: kit.audioEncoder,
            featureExtractor: kit.featureExtractor,
            segmentSeeker: kit.segmentSeeker,
            textDecoder: kit.textDecoder,
            tokenizer: tokenizer,
            audioProcessor: kit.audioProcessor,
            decodingOptions: decodingOptions(),
            eventHandler: eventHandler
        )
        transcriber = created
        updateContext(streamID) { context in
            context.transcriber = created
        }
        logger.debug(
            "Created audio transcriber",
            metadata: ["streamId": .string(streamID.uuidString)]
        )
        return created
    }

    private func cleanupTranscriberIfIdle() {
        guard contexts.isEmpty else { return }
        if transcriber != nil {
            logger.debug("Disposing audio transcriber after stream finished")
        }
        transcriber = nil
    }

    private func handleAudioEngineConfigChange() async {
        logger.debug("Audio engine configuration changed")
        // await reset()
    }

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
            verbose: true,
            task: .transcribe,
            language: languageCode,
            detectLanguage: languageCode == nil,
            skipSpecialTokens: true,
        )
        return options
    }

    fileprivate func emitError(_ message: String, streamID: UUID) async {
        guard let context = contexts[streamID] else { return }
        context.continuation.yield(.error(message))
        await finishContext(id: streamID)
    }

    private func finishContext(id: UUID) async {
        guard let context = contexts.removeValue(forKey: id) else { return }
        await finishContext(id: id, context: context)
    }

    private func finishContext(id: UUID, context: RecordingContext) async {
        if activeContextID == id {
            activeContextID = nil
        }
        cancelStartWatchdog()
        context.continuation.yield(.finished)
        context.continuation.finish()
        cleanupTranscriberIfIdle()
    }

    private func updateContext(
        _ id: UUID,
        with update: (inout RecordingContext) -> Void
    ) {
        guard var context = contexts[id] else { return }
        update(&context)
        contexts[id] = context
    }

    private func scheduleStartWatchdog(for streamID: UUID) {
        startWatchdogTask?.cancel()
        startWatchdogTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: startWatchdogTimeoutNanoseconds)
            await self.handleStartWatchdog(streamID: streamID)
        }
    }

    private func cancelStartWatchdog() {
        startWatchdogTask?.cancel()
        startWatchdogTask = nil
    }

    private func handleStartWatchdog(streamID: UUID) async {
        guard let context = contexts[streamID], context.hasStarted == false else { return }
        logger.error(
            "Microphone stream failed to start",
            metadata: ["streamId": .string(streamID.uuidString)]
        )
        context.continuation.yield(.error("Microphone input produced no audio."))
        await stopRecording(targetID: streamID)
    }

    fileprivate func handleTranscriberEvent(
        contextID: UUID,
        event: LiveAudioStreamEvent
    ) async {
        guard var context = contexts[contextID] else { return }

        switch event {
        case .started:
            if context.hasStarted == false {
                context.hasStarted = true
                contexts[contextID] = context
                cancelStartWatchdog()
                context.continuation.yield(.started)
            }

        case let .transcript(text, silence):
            let segmentID = context.nextSegmentID
            context.nextSegmentID += 1
            contexts[contextID] = context
            let snapshot = TranscriptionEvent.Snapshot(
                transcripts: [TranscriptionEvent.Segment(id: segmentID, text: text)],
                languageCode: languageCode
            )
            context.continuation.yield(.transcriptedSegments(snapshot))
            logger.debug(
                "Whisper chunk emitted",
                metadata: [
                    "streamId": .string(contextID.uuidString),
                    "silenceSeconds": .string(formatSilence(silence))
                ]
            )

        case .finished:
            await finishContext(id: contextID)

        case let .error(message):
            context.continuation.yield(.error(message))
            await finishContext(id: contextID)
        }
    }

    private func formatSilence(_ duration: Duration) -> String {
        let components = duration.components
        let seconds = Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
        return String(format: "%.2f", seconds)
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
