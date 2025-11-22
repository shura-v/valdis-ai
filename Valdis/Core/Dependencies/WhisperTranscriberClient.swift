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
    private var transcriber: WhisperAudioStreamTranscriber?

    private struct RecordingContext {
        let id: UUID
        var transcriber: WhisperAudioStreamTranscriber
        let continuation: AsyncStream<TranscriptionEvent>.Continuation
        var task: Task<Void, Never>?
        var hasStarted: Bool
    }

    private var contexts: [UUID: RecordingContext] = [:]
    private var activeContextID: UUID?
    private var currentConfiguration: WhisperTranscriberClient.Configuration?
    private var startWatchdogs: [UUID: Task<Void, Never>] = [:]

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
            logLevel: .debug,
            prewarm: false,
            load: true,
            download: false,
        )
        logger.info("Preparing WhisperKit runtime", metadata: ["modelID": "\(modelID)"])
        let runtime = try await WhisperKit(config)
        logger.info("Prepared WhisperKit runtime")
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
                hasStarted: false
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
            self.startWatchdogs[streamID] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                await self?.ensureStreamStarted(streamID: streamID)
            }
        }

        return stream
    }

    func stopRecording(targetID: UUID? = nil) async {
        let streamID = targetID ?? activeContextID
        guard let streamID, let context = contexts[streamID] else { return }
        if activeContextID == streamID {
            activeContextID = nil
        }
        if context.hasStarted {
            logger.info(
                "Stopping audio transcriber",
                metadata: ["streamId": .string(streamID.uuidString)]
            )
            await context.transcriber.stopStreamTranscription()
        }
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
    ) throws -> WhisperAudioStreamTranscriber {
        guard let kit else {
            throw WhisperTranscriberClient.WhisperTranscriberError.notPrepared
        }
        let stateHandler: WhisperAudioStreamTranscriberCallback = { [weak self] oldState, newState in
            guard let self else { return }
            Task {
                let newCount = newState.confirmedSegments.count - oldState.confirmedSegments.count
                if newCount > 0 {
                    let appended = newState.confirmedSegments.suffix(newCount).map(\.text).joined(separator: " | ")
                    self.logger.debug(
                        "Whisper confirmed segments appended",
                        metadata: ["segments": .string(appended)]
                    )
                }
                let oldSnapshot = StreamStateSnapshot(state: oldState)
                let newSnapshot = StreamStateSnapshot(state: newState)
                await self.handleStateChange(
                    contextID: streamID,
                    oldState: oldSnapshot,
                    newState: newSnapshot
                )
            }
        }
        let created = WhisperAudioStreamTranscriber(
            audioEncoder: kit.audioEncoder,
            featureExtractor: kit.featureExtractor,
            segmentSeeker: kit.segmentSeeker,
            textDecoder: kit.textDecoder,
            tokenizer: tokenizer,
            audioProcessor: kit.audioProcessor,
            decodingOptions: decodingOptions(),
//             useVAD: true,
            stateChangeCallback: stateHandler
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
        inputs.map { "\($0.name ?? "unknown"):\($0.id)" }.joined(separator: ", ")
    }
}

private extension WhisperTranscriberRuntime {
    struct StreamStateSnapshot: Equatable, Sendable {
        var isRecording: Bool
        var currentText: String
        var confirmedSegments: [TranscriptionEvent.Segment]
        var unconfirmedSegments: [TranscriptionEvent.Segment]

        init(
            isRecording: Bool,
            currentText: String,
            confirmedSegments: [TranscriptionEvent.Segment],
            unconfirmedSegments: [TranscriptionEvent.Segment]
        ) {
            self.isRecording = isRecording
            self.currentText = currentText
            self.confirmedSegments = confirmedSegments
            self.unconfirmedSegments = unconfirmedSegments
        }

        init(state: WhisperAudioStreamTranscriber.State) {
            self.isRecording = state.isRecording
            self.currentText = PlaceholderSanitizer.sanitize(state.currentText)
            self.confirmedSegments = Self.mapSegments(state.confirmedSegments)
            self.unconfirmedSegments = Self.mapSegments(state.unconfirmedSegments)
        }

        static func mapSegments(
            _ segments: [TranscriptionSegment]
        ) -> [TranscriptionEvent.Segment] {
            segments.map { segment in
                TranscriptionEvent.Segment(
                    id: segment.id,
                    start: segment.start,
                    end: segment.end,
                    text: PlaceholderSanitizer.sanitize(segment.text),
                    noSpeechProbability: segment.noSpeechProb
                )
            }
        }
    }

    enum PlaceholderSanitizer {
        private static let waitingForSpeechPlaceholder = "Waiting for speech..."

        static func sanitize(_ text: String) -> String {
            text == waitingForSpeechPlaceholder ? "" : text
        }
    }

    func decodingOptions() -> DecodingOptions {
        let options = DecodingOptions(
            verbose: true,
            task: .transcribe,
            language: languageCode,
            detectLanguage: languageCode == nil,
            skipSpecialTokens: true,
        )
        return options
    }

    func emitError(_ message: String, streamID: UUID) async {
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
        context.continuation.yield(.finished)
        context.continuation.finish()
        startWatchdogs[id]?.cancel()
        startWatchdogs.removeValue(forKey: id)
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

    private func ensureStreamStarted(streamID: UUID) async {
        guard let context = contexts[streamID], context.hasStarted == false else { return }
        logger.warning(
            "No audio buffers received after start",
            metadata: ["streamId": .string(streamID.uuidString)]
        )
        await emitError("Audio input did not start. Check microphone routing.", streamID: streamID)
    }

    func handleStateChange(
        contextID: UUID,
        oldState: StreamStateSnapshot,
        newState: StreamStateSnapshot
    ) async {
        guard newState.currentText != oldState.currentText ||
                newState.unconfirmedSegments != oldState.unconfirmedSegments ||
                newState.confirmedSegments != oldState.confirmedSegments ||
                newState.isRecording != oldState.isRecording
        else {
            return
        }
        guard let context = contexts[contextID] else { return }
        if context.hasStarted == false {
            var updated = context
            updated.hasStarted = true
            contexts[contextID] = updated
        }

        let snapshot = TranscriptionEvent.Snapshot(
            confirmedSegments: newState.confirmedSegments,
            pendingSegments: newState.unconfirmedSegments,
            languageCode: languageCode
        )

        if newState.isRecording {
            context.continuation.yield(.partial(snapshot))
        } else {
            context.continuation.yield(.final(snapshot))
            await finishContext(id: contextID)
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
