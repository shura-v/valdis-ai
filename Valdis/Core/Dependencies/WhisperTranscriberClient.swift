import AVFoundation
import Dependencies
import Logging
@preconcurrency import WhisperKit
import XCTestDynamicOverlay

struct WhisperTranscriberClient: Sendable {
    var prepare: @Sendable (_ configuration: Configuration) async throws -> Void
    var startRecording: @Sendable () async throws -> AsyncStream<TranscriptionEvent>
    var stopRecording: @Sendable () async -> Void
    var transcribe: @Sendable (_ buffer: AudioBuffer) async throws -> AsyncStream<TranscriptionEvent>
    var reset: @Sendable () async -> Void
}

extension WhisperTranscriberClient {
    struct Configuration: Equatable, Sendable {
        var modelID: String?
        var fallbackModelID: String
        var languageCode: String?

        init(
            modelID: String? = nil,
            fallbackModelID: String,
            languageCode: String? = nil
        ) {
            self.modelID = modelID
            self.fallbackModelID = fallbackModelID
            self.languageCode = languageCode
        }
    }

    struct AudioBuffer: Equatable, Sendable {
        var samples: [Float]
        var sampleRate: Double

        init(samples: [Float], sampleRate: Double = Double(WhisperKit.sampleRate)) {
            self.samples = samples
            self.sampleRate = sampleRate
        }

        init?(pcmBuffer: AVAudioPCMBuffer) {
            guard let channelData = pcmBuffer.floatChannelData else { return nil }
            let channelCount = Int(pcmBuffer.format.channelCount)
            let frameLength = Int(pcmBuffer.frameLength)
            if channelCount == 0 || frameLength == 0 {
                return nil
            }

            var monoSamples = [Float](repeating: 0, count: frameLength)
            let divisor = Float(channelCount)
            for frame in 0..<frameLength {
                var mixed: Float = 0
                for channelIndex in 0..<channelCount {
                    mixed += channelData[channelIndex][frame]
                }
                monoSamples[frame] = mixed / divisor
            }

            self.init(samples: monoSamples, sampleRate: Double(pcmBuffer.format.sampleRate))
        }
    }
}

extension WhisperTranscriberClient {
    struct RecordingStream: Sendable {
        var events: AsyncStream<TranscriptionEvent>
        var stop: @Sendable () async -> Void

        init(
            events: AsyncStream<TranscriptionEvent>,
            stop: @escaping @Sendable () async -> Void
        ) {
            self.events = events
            self.stop = stop
        }
    }

    func recordingStream() async throws -> RecordingStream {
        let events = try await startRecording()
        return RecordingStream(
            events: events,
            stop: { await stopRecording() }
        )
    }

    enum WhisperTranscriberError: Swift.Error, Equatable, Sendable {
        case invalidModelSelection
        case microphonePermissionDenied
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
            transcribe: { buffer in
                try await runtime.transcribe(buffer: buffer)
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
        transcribe: @escaping @Sendable (_ buffer: AudioBuffer) async throws -> AsyncStream<TranscriptionEvent> = { _ in
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        reset: @escaping @Sendable () async -> Void = {}
    ) -> Self {
        Self(
            prepare: prepare,
            startRecording: startRecording,
            stopRecording: stopRecording,
            transcribe: transcribe,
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
        transcribe: { _ in
            XCTFail("WhisperTranscriberClient.transcribe is unimplemented")
            return AsyncStream { $0.finish() }
        },
        reset: {
            XCTFail("WhisperTranscriberClient.reset is unimplemented")
        }
    )
}

extension WhisperTranscriberClient {
    static func deterministic(events: [TranscriptionEvent]) -> Self {
        Self.test(
            startRecording: {
                AsyncStream { continuation in
                    let task = Task {
                        for event in events {
                            continuation.yield(event)
                            try? await Task.sleep(nanoseconds: 10_000)
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        task.cancel()
                    }
                }
            },
            transcribe: { _ in
                AsyncStream { continuation in
                    let task = Task {
                        for event in events {
                            continuation.yield(event)
                            try? await Task.sleep(nanoseconds: 10_000)
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        task.cancel()
                    }
                }
            }
        )
    }
}

private final actor WhisperTranscriberRuntime {
    private let logger: Logger

    private var kit: WhisperKit?
    private var languageCode: String?

    private struct RecordingContext {
        let id: UUID
        let transcriber: AudioStreamTranscriber
        let continuation: AsyncStream<TranscriptionEvent>.Continuation
        let task: Task<Void, Never>?
    }

    private var contexts: [UUID: RecordingContext] = [:]
    private var activeContextID: UUID?

    init(logger: Logger) {
        self.logger = logger
    }

    func prepare(configuration: WhisperTranscriberClient.Configuration) async throws {
        await stopRecording()
        let resolvedModel = configuration.modelID?.nonBlank ?? configuration.fallbackModelID.nonBlank
        guard let modelID = resolvedModel else {
            logger.error("No STT model available during prepare")
            throw WhisperTranscriberClient.WhisperTranscriberError.invalidModelSelection
        }
        kit = nil
        languageCode = configuration.languageCode

        let config = WhisperKitConfig(
            model: modelID,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: true
        )
        logger.info("Preparing WhisperKit runtime", metadata: ["modelID": "\(modelID)"])
        let runtime = try await WhisperKit(config)
        logger.info("Prepared WhisperKit runtime")
        kit = runtime
    }

    func startRecording() async throws -> AsyncStream<TranscriptionEvent> {
        guard let kit else {
            throw WhisperTranscriberClient.WhisperTranscriberError.notPrepared
        }
        guard activeContextID == nil else {
            throw WhisperTranscriberClient.WhisperTranscriberError.recordingAlreadyRunning
        }
        guard await AudioProcessor.requestRecordPermission() else {
            throw WhisperTranscriberClient.WhisperTranscriberError.microphonePermissionDenied
        }
        guard let tokenizer = kit.tokenizer else {
            throw WhisperTranscriberClient.WhisperTranscriberError.tokenizerUnavailable
        }

        let filter = SpecialTokenFilter(tokenizer: tokenizer)
        let streamID = UUID()
        let stateHandler: AudioStreamTranscriberCallback = { [weak self] oldState, newState in
            guard let self else { return }
            let oldSnapshot = StreamStateSnapshot(state: oldState, filter: filter)
            let newSnapshot = StreamStateSnapshot(state: newState, filter: filter)
            Task {
                await self.handleStateChange(
                    contextID: streamID,
                    oldState: oldSnapshot,
                    newState: newSnapshot
                )
            }
        }
        let transcriber = AudioStreamTranscriber(
            audioEncoder: kit.audioEncoder,
            featureExtractor: kit.featureExtractor,
            segmentSeeker: kit.segmentSeeker,
            textDecoder: kit.textDecoder,
            tokenizer: tokenizer,
            audioProcessor: kit.audioProcessor,
            decodingOptions: decodingOptions(),
            stateChangeCallback: stateHandler
        )
        let stream = AsyncStream<TranscriptionEvent>(
            bufferingPolicy: .bufferingNewest(64)
        ) { continuation in
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task {
                    await self.stopRecording(targetID: streamID)
                }
            }
            let task = Task { [weak self] in
                guard let self else { return }
                do {
                    try await transcriber.startStreamTranscription()
                } catch is CancellationError {
                    self.logger.debug("Recording task cancelled")
                } catch {
                    self.logger.error(
                        "Streaming transcription failed",
                        metadata: ["error": "\(error)"]
                    )
                    await self.emitError(String(describing: error), streamID: streamID)
                }
                await self.finishContext(id: streamID)
            }
            self.contexts[streamID] = RecordingContext(
                id: streamID,
                transcriber: transcriber,
                continuation: continuation,
                task: task
            )
            self.activeContextID = streamID
        }

        return stream
    }

    func stopRecording(targetID: UUID? = nil) async {
        let streamID = targetID ?? activeContextID
        guard let streamID, let context = contexts[streamID] else { return }
        if activeContextID == streamID {
            activeContextID = nil
        }
        await context.transcriber.stopStreamTranscription()
        await context.task?.value
        await finishContext(id: streamID)
    }

    func transcribe(buffer: WhisperTranscriberClient.AudioBuffer) async throws -> AsyncStream<TranscriptionEvent> {
        guard kit != nil else {
            throw WhisperTranscriberClient.WhisperTranscriberError.notPrepared
        }
        guard buffer.sampleRate == Double(WhisperKit.sampleRate) else {
            throw WhisperTranscriberClient.WhisperTranscriberError.unsupportedSampleRate(buffer.sampleRate)
        }
        let samples = buffer.samples
        return AsyncStream { continuation in
            let task = Task {
                await self.performBufferTranscription(
                    samples: samples,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func reset() async {
        await stopRecording()
        kit = nil
        languageCode = nil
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

        init(state: AudioStreamTranscriber.State, filter: SpecialTokenFilter) {
            self.isRecording = state.isRecording
            self.currentText = filter.clean(text: state.currentText)
            self.confirmedSegments = Self.mapSegments(state.confirmedSegments, filter: filter)
            self.unconfirmedSegments = Self.mapSegments(state.unconfirmedSegments, filter: filter)
        }

        static func mapSegments(
            _ segments: [TranscriptionSegment],
            filter: SpecialTokenFilter
        ) -> [TranscriptionEvent.Segment] {
            segments.map { segment in
                TranscriptionEvent.Segment(
                    id: segment.id,
                    start: segment.start,
                    end: segment.end,
                    text: filter.clean(tokens: segment.tokens, fallback: segment.text),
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

    struct SpecialTokenFilter: Sendable {
        let tokenizer: (any WhisperTokenizer)?

        private var specialTokenBegin: Int? {
            tokenizer?.specialTokens.specialTokenBegin
        }

        func clean(tokens: [Int], fallback: String) -> String {
            let sanitizedFallback = PlaceholderSanitizer.sanitize(fallback)
            guard let tokenizer, let specialTokenBegin else { return sanitizedFallback }
            let filtered = tokens.filter { $0 < specialTokenBegin }
            guard filtered.count != tokens.count else { return sanitizedFallback }
            guard filtered.isEmpty == false else { return "" }
            return PlaceholderSanitizer.sanitize(tokenizer.decode(tokens: filtered))
        }

        func clean(text: String) -> String {
            let sanitized = PlaceholderSanitizer.sanitize(text)
            guard let tokenizer, let specialTokenBegin else { return sanitized }
            let tokenized = tokenizer.encode(text: sanitized)
            guard tokenized.contains(where: { $0 >= specialTokenBegin }) else { return sanitized }
            let filtered = tokenized.filter { $0 < specialTokenBegin }
            guard filtered.isEmpty == false else { return "" }
            return PlaceholderSanitizer.sanitize(tokenizer.decode(tokens: filtered))
        }
    }

    func decodingOptions() -> DecodingOptions {
        var options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: languageCode,
            temperature: 0,
            temperatureIncrementOnFallback: 0.2,
            temperatureFallbackCount: 2,
            chunkingStrategy: ChunkingStrategy.none
        )
        options.detectLanguage = languageCode == nil
        return options
    }

    func emitError(_ message: String, streamID: UUID) async {
        guard let context = contexts[streamID] else { return }
        context.continuation.yield(.error(message))
        await finishContext(id: streamID)
    }

    func finishContext(id: UUID) async {
        guard let context = contexts.removeValue(forKey: id) else { return }
        if activeContextID == id {
            activeContextID = nil
        }
        context.continuation.yield(.finished)
        context.continuation.finish()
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

        let snapshot = TranscriptionEvent.Snapshot(
            text: makeSnapshotText(from: newState),
            segments: newState.confirmedSegments + newState.unconfirmedSegments,
            languageCode: languageCode
        )

        if newState.isRecording {
            context.continuation.yield(.partial(snapshot))
        } else {
            context.continuation.yield(.final(snapshot))
            await finishContext(id: contextID)
        }
    }

    func makeSnapshotText(from state: StreamStateSnapshot) -> String {
        let confirmed = state.confirmedSegments.map(\.text).joined()
        let pending = state.unconfirmedSegments.map(\.text).joined()
        return confirmed + pending + state.currentText
    }

    func performBufferTranscription(
        samples: [Float],
        continuation: AsyncStream<TranscriptionEvent>.Continuation
    ) async {
        do {
            try Task.checkCancellation()
            guard let kit else {
                continuation.yield(.error("Transcriber reset during buffer processing"))
                continuation.yield(.finished)
                continuation.finish()
                return
            }
            let results = try await kit.transcribe(
                audioArray: samples,
                decodeOptions: decodingOptions()
            )
            let segments = results.flatMap(\.segments)
            let mergedText = results
                .map(\.text)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let filter = SpecialTokenFilter(tokenizer: kit.tokenizer)
            let sanitizedMergedText = filter.clean(text: mergedText)
            let sanitizedSegments = StreamStateSnapshot.mapSegments(segments, filter: filter)
            let fallbackText = sanitizedSegments.map(\.text).joined()
            let text: String
            if sanitizedMergedText.isEmpty {
                text = fallbackText
            } else {
                text = sanitizedMergedText
            }
            let snapshot = TranscriptionEvent.Snapshot(
                text: text,
                segments: sanitizedSegments,
                languageCode: results.first?.language ?? languageCode
            )
            continuation.yield(.final(snapshot))
        } catch is CancellationError {
            logger.debug("Buffer transcription cancelled")
        } catch {
            logger.error(
                "Buffer transcription failed",
                metadata: ["error": "\(error)"]
            )
            continuation.yield(.error(String(describing: error)))
        }
        continuation.yield(.finished)
        continuation.finish()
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
