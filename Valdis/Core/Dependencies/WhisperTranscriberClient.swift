import AVFoundation
import Dependencies
import Logging
@preconcurrency import WhisperKit
import XCTestDynamicOverlay

struct WhisperTranscriberClient: Sendable {
    var prepare: @Sendable (_ configuration: Configuration) async throws -> Void
    var startRecording: @Sendable () async throws -> AsyncStream<TranscriptionEvent>
    var stopRecording: @Sendable () async -> Void
    var restartRecording: @Sendable () async throws -> AsyncStream<TranscriptionEvent>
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
            restartRecording: {
                try await runtime.restartRecording()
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
        restartRecording: @escaping @Sendable () async throws -> AsyncStream<TranscriptionEvent> = {
            AsyncStream { $0.finish() }
        },
        reset: @escaping @Sendable () async -> Void = {}
    ) -> Self {
        Self(
            prepare: prepare,
            startRecording: startRecording,
            stopRecording: stopRecording,
            restartRecording: restartRecording,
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
        restartRecording: {
            XCTFail("WhisperTranscriberClient.restartRecording is unimplemented")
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
            }
        )
    }
}

private final actor WhisperTranscriberRuntime {
    private let logger: Logger

    private var kit: WhisperKit?
    private var languageCode: String?
    private var transcriber: AudioStreamTranscriber?
    private var lastDeliveredSegmentID: Int?

    private struct RecordingContext {
        let id: UUID
        let transcriber: AudioStreamTranscriber
        let continuation: AsyncStream<TranscriptionEvent>.Continuation
        let task: Task<Void, Never>?
        var hasStarted: Bool
    }

    private var contexts: [UUID: RecordingContext] = [:]
    private var activeContextID: UUID?
    private var currentConfiguration: WhisperTranscriberClient.Configuration?

    init(logger: Logger) {
        self.logger = logger
    }

    func prepare(configuration: WhisperTranscriberClient.Configuration) async throws {
        if let currentConfiguration, currentConfiguration == configuration, kit != nil {
            return
        }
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
        currentConfiguration = configuration
        transcriber = nil
        lastDeliveredSegmentID = nil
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
        let anchor = lastDeliveredSegmentID ?? -1
        let streamID = UUID()
        let stateHandler: AudioStreamTranscriberCallback = { [weak self] oldState, newState in
            guard let self else { return }
            Task {
                if newState.isRecording == false {
                    self.logger.info(
                        "Whisper raw final state",
                        metadata: ["state": .string(String(describing: newState))]
                    )
                }
                let oldSnapshot = StreamStateSnapshot(state: oldState, filter: filter)
                let newSnapshot = StreamStateSnapshot(state: newState, filter: filter)
                await self.handleStateChange(
                    contextID: streamID,
                    oldState: oldSnapshot,
                    newState: newSnapshot,
                    anchorSegmentID: anchor
                )
            }
        }
        let transcriber: AudioStreamTranscriber
        if let existing = transcriber {
            transcriber = existing
        } else {
            let created = AudioStreamTranscriber(
                audioEncoder: kit.audioEncoder,
                featureExtractor: kit.featureExtractor,
                segmentSeeker: kit.segmentSeeker,
                textDecoder: kit.textDecoder,
                tokenizer: tokenizer,
                audioProcessor: kit.audioProcessor,
                decodingOptions: decodingOptions(),
                useVAD: true,
                stateChangeCallback: stateHandler
            )
            transcriber = created
            self.transcriber = created
            lastDeliveredSegmentID = nil
        }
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
                task: task,
                hasStarted: false
            )
            self.activeContextID = streamID
        }

        return stream
    }

    func restartRecording() async throws -> AsyncStream<TranscriptionEvent> {
        await stopRecording()
        return try await startRecording()
    }

    func stopRecording(targetID: UUID? = nil) async {
        let streamID = targetID ?? activeContextID
        guard let streamID, let context = contexts[streamID] else { return }
        if activeContextID == streamID {
            activeContextID = nil
        }
        if context.hasStarted {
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
    }

    func handleStateChange(
        contextID: UUID,
        oldState: StreamStateSnapshot,
        newState: StreamStateSnapshot,
        anchorSegmentID: Int
    ) async {
        guard newState.currentText != oldState.currentText ||
                newState.unconfirmedSegments != oldState.unconfirmedSegments ||
                newState.confirmedSegments != oldState.confirmedSegments ||
                newState.isRecording != oldState.isRecording
        else {
            return
        }
        let maxConfirmed = newState.confirmedSegments.map(\.id).max()
        if let maxConfirmed {
            lastDeliveredSegmentID = max(lastDeliveredSegmentID ?? -1, maxConfirmed)
        }
        guard let context = contexts[contextID] else { return }
        if context.hasStarted == false {
            var updated = context
            updated.hasStarted = true
            contexts[contextID] = updated
        }

        let snapshot = TranscriptionEvent.Snapshot(
            text: makeSnapshotText(from: newState, anchor: anchorSegmentID),
            segments: filteredSegments(from: newState, anchor: anchorSegmentID),
            languageCode: languageCode
        )

        if newState.isRecording {
            context.continuation.yield(.partial(snapshot))
        } else {
            context.continuation.yield(.final(snapshot))
            await finishContext(id: contextID)
        }
    }

    func filteredSegments(from state: StreamStateSnapshot, anchor: Int) -> [TranscriptionEvent.Segment] {
        let confirmed = state.confirmedSegments.filter { $0.id > anchor }
        let pending = state.unconfirmedSegments.filter { $0.id > anchor }
        return confirmed + pending
    }

    func makeSnapshotText(from state: StreamStateSnapshot, anchor: Int) -> String {
        let confirmed = state.confirmedSegments.filter { $0.id > anchor }.map(\.text).joined()
        let pending = state.unconfirmedSegments.filter { $0.id > anchor }.map(\.text).joined()
        return confirmed + pending + state.currentText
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
