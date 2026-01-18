//  For licensing see accompanying LICENSE.md file.
//  Copyright © 2024 Argmax, Inc. All rights reserved.

import Foundation
import Logging
@preconcurrency import WhisperKit

enum LiveAudioStreamEvent: Sendable {
    case started
    case transcript(text: String)
    case finished
    case error(LiveAudioStreamTranscriberError)
}

struct LiveAudioStreamTranscriberError: Swift.Error, Equatable, Sendable {
    enum Code: String, Equatable, Sendable {
        case unknown
        case microphonePermissionDenied
        case microphoneDisconnected
        case microphoneInputSilent
        case streamingLoopFailed
        case chunkTranscriptionFailed
        case startFailed
    }

    var code: Code
    var details: [String: String]
    var customMessage: String?

    init(code: Code = .unknown, message: String? = nil, details: [String: String] = [:]) {
        self.code = code
        self.customMessage = message
        self.details = details
    }

    var message: String {
        if let custom = customMessage { return custom }

        switch code {
        case .unknown:
            return "Unknown error."
        case .microphonePermissionDenied:
            return "Microphone access was not granted."
        case .microphoneDisconnected:
            return "Microphone disconnected."
        case .microphoneInputSilent:
            return "Microphone input produced no audio."
        case .streamingLoopFailed:
            return "Streaming transcription failed."
        case .chunkTranscriptionFailed:
            return "Unable to transcribe audio."
        case .startFailed:
            return "Unable to start transcription."
        }
    }
}

typealias LiveAudioStreamTranscriberCallback = @Sendable (LiveAudioStreamEvent) -> Void

actor LiveAudioStreamTranscriber {
    private static let transcriptBlacklist: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\bd\wm\w\s?(T|Т)\S*k\b"#, // DimaTorzok
            #"А\.Семкин"#,
            #"^\s*Thank you\.\s*$"#, // exact "Thank you."
            #"^\s*Thank you\.\sThank you\s*$"#, // exact "Thank you."
            #"^.зв$"#,
            #"(?i)\bdСпасибо за просмотр\b"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private let logger = Logger(label: "LiveAudioStreamTranscriber")
    private let eventHandler: LiveAudioStreamTranscriberCallback?
    private let transcribeTask: TranscribeTask
    private let audioProcessor: any AudioProcessing
    private let decodingOptions: DecodingOptions
    private let silenceThreshold: Float
    private let compressionCheckWindow: Int
    private let silenceDelay: Duration
    private let pollIntervalNanoseconds: UInt64
    private let clock = ContinuousClock()

    private var isRecording = false
    private var isPaused = false
    private var hasPendingSpeech = false
    private var lastSampleOffset = 0
    private var lastVadSampleOffset = 0
    private var silenceBeganAt: ContinuousClock.Instant?
    private var didEmitStarted = false
    private var didEmitError = false

    init(
        audioEncoder: any AudioEncoding,
        featureExtractor: any FeatureExtracting,
        segmentSeeker: any SegmentSeeking,
        textDecoder: any TextDecoding,
        tokenizer: any WhisperTokenizer,
        audioProcessor: any AudioProcessing,
        decodingOptions: DecodingOptions,
        silenceThreshold: Float = 0.3,
        compressionCheckWindow: Int = 60,
        silenceDelay: Duration = .milliseconds(1_200),
        pollIntervalNanoseconds: UInt64 = 100_000_000,
        eventHandler: LiveAudioStreamTranscriberCallback?
    ) {
        self.transcribeTask = TranscribeTask(
            currentTimings: TranscriptionTimings(),
            progress: Progress(),
            audioProcessor: audioProcessor,
            audioEncoder: audioEncoder,
            featureExtractor: featureExtractor,
            segmentSeeker: segmentSeeker,
            textDecoder: textDecoder,
            tokenizer: tokenizer
        )
        self.audioProcessor = audioProcessor
        self.decodingOptions = decodingOptions
        self.silenceThreshold = silenceThreshold
        self.compressionCheckWindow = compressionCheckWindow
        self.silenceDelay = silenceDelay
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.eventHandler = eventHandler
    }

    func startStreamTranscription() async throws {
        guard isRecording == false else { return }
        didEmitError = false
        guard await AudioProcessor.requestRecordPermission() else {
            emitErrorOnce(
                LiveAudioStreamTranscriberError(code: .microphonePermissionDenied)
            )
            return
        }
        isRecording = true
        isPaused = false
        didEmitStarted = false
        try audioProcessor.startRecordingLive { _ in }
        await realtimeLoop()
    }

    func stopStreamTranscription() async {
        guard isRecording else { return }
        stopRecordingInternal()
        eventHandler?(.finished)
    }

    func pauseStreamTranscription() {
        guard isRecording, isPaused == false else { return }
        audioProcessor.pauseRecording()
        isPaused = true
    }

    func resumeStreamTranscription() async throws {
        guard isRecording, isPaused else { return }
        try audioProcessor.resumeRecordingLive(inputDeviceID: nil, callback: nil)
        isPaused = false
    }

    private func realtimeLoop() async {
        while isRecording {
            guard isPaused == false else {
                try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                continue
            }
            do {
                try await monitorBuffer()
            } catch is CancellationError {
                break
            } catch {
                stopRecordingInternal()
                emitErrorOnce(
                    LiveAudioStreamTranscriberError(code: .streamingLoopFailed)
                )
                break
            }
            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
    }

    private func monitorBuffer() async throws {
        let samples = audioProcessor.audioSamples
        let totalSamples = samples.count
        let newVadSampleCount = totalSamples - lastVadSampleOffset

        if newVadSampleCount > 0 {
            lastVadSampleOffset = totalSamples
            emitStartedEventIfNeeded()
            let seconds = Float(newVadSampleCount) / Float(WhisperKit.sampleRate)
            let voiceDetected = AudioProcessor.isVoiceDetected(
                in: audioProcessor.relativeEnergy,
                nextBufferInSeconds: seconds,
                silenceThreshold: silenceThreshold
            )
            if voiceDetected {
                hasPendingSpeech = true
                silenceBeganAt = nil
                return
            }
        }

        guard hasPendingSpeech else { return }

        if let start = silenceBeganAt {
            let elapsed = clock.now - start
            if elapsed >= silenceDelay {
                try await flushPendingSamples()
            }
        } else {
            silenceBeganAt = clock.now
        }
    }

    private func flushPendingSamples() async throws {
        guard hasPendingSpeech else { return }
        let samples = audioProcessor.audioSamples
        guard samples.count > lastSampleOffset else { return }
        let chunk = Array(samples[lastSampleOffset..<samples.count])
        lastSampleOffset = samples.count
        lastVadSampleOffset = samples.count
        guard chunk.isEmpty == false else { return }

        do {
            let transcription = try await transcribeAudioSamples(chunk)
            let text = transcription.segments
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.isEmpty == false }
                .joined(separator: " ")
            hasPendingSpeech = false
            silenceBeganAt = nil
            emitStartedEventIfNeeded()
            guard text.isEmpty == false else { return }
            if isBlacklisted(text) {
                logger.info("Transcript dropped due to blacklist")
                return
            }
            eventHandler?(.transcript(text: text))
        } catch {
            emitErrorOnce(
                LiveAudioStreamTranscriberError(code: .chunkTranscriptionFailed)
            )
            throw error
        }
    }

    private func stopRecordingInternal() {
        isRecording = false
        isPaused = false
        // Manual stop represents a hard cancel per spec, so we do not flush `hasPendingSpeech`;
        // only silence-based flushes emit text (see docs/whisper-kit-library.md).
        audioProcessor.stopRecording()
        hasPendingSpeech = false
        silenceBeganAt = nil
        lastSampleOffset = 0
        lastVadSampleOffset = 0
        didEmitStarted = false
    }

    private func emitStartedEventIfNeeded() {
        guard didEmitStarted == false else { return }
        didEmitStarted = true
        eventHandler?(.started)
    }

    private func transcribeAudioSamples(_ samples: [Float]) async throws -> TranscriptionResult {
        let options = decodingOptions
        let window = compressionCheckWindow
        return try await transcribeTask.run(audioArray: samples, decodeOptions: options) { progress in
            LiveAudioStreamTranscriber.shouldStopEarly(
                progress: progress,
                options: options,
                compressionCheckWindow: window
            )
        }
    }

    private func emitErrorOnce(_ error: LiveAudioStreamTranscriberError) {
        guard didEmitError == false else { return }
        didEmitError = true
        eventHandler?(.error(error))
    }

    private func isBlacklisted(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return LiveAudioStreamTranscriber.transcriptBlacklist.contains { expression in
            expression.firstMatch(in: text, range: range) != nil
        }
    }

    private static func shouldStopEarly(
        progress: TranscriptionProgress,
        options: DecodingOptions,
        compressionCheckWindow: Int
    ) -> Bool? {
        let currentTokens = progress.tokens
        if currentTokens.count > compressionCheckWindow {
            let checkTokens: [Int] = currentTokens.suffix(compressionCheckWindow)
            let compressionRatio = TextUtilities.compressionRatio(of: checkTokens)
            if compressionRatio > options.compressionRatioThreshold ?? 0.0 {
                return false
            }
        }
        if let avgLogprob = progress.avgLogprob, let logProbThreshold = options.logProbThreshold {
            if avgLogprob < logProbThreshold {
                return false
            }
        }
        return nil
    }
}
