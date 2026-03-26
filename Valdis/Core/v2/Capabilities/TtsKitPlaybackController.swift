//
//  TtsKitPlaybackController.swift
//  Valdis
//
//  Created by super on 23.03.2026.
//
import Foundation
import Logging
import TTSKit



actor TtsKitPlaybackController {
    final class PlaybackRunState: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true

        func deactivate() {
            lock.lock()
            active = false
            lock.unlock()
        }

        func isActive() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return active
        }
    }

    nonisolated static let amplitudeMultiplier: Double = 1
    private let playbackStrategy: PlaybackStrategy
    private let logger = Logger(label: "Capabilities.TtsKitPlaybackController")

    private var tts: TTSKit?
    private var loadingTask: Task<TTSKit, Error>?
    private var loadingModelFolder: URL?
    private var loadingToken: UUID?
    private var loadingWaiterCount = 0
    private var activeSynthesisID: UUID?
    private var activeTask: Task<Void, Never>?
    private var activeRunState: PlaybackRunState?

    init(
        playbackStrategy: PlaybackStrategy
    ) {
        self.playbackStrategy = playbackStrategy
    }

    func start(
        id: UUID,
        modelID: String,
        modelFolder: URL,
        text: String,
        speaker: Qwen3Speaker,
        language: Qwen3Language,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void,
        onAmplitude: @escaping @Sendable (Double) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) async throws {
        await stopActivePlaybackIfNeeded()
        activeSynthesisID = id
        let runState = PlaybackRunState()
        activeRunState = runState
        let tts: TTSKit
        do {
            tts = try await loadTtsIfNeeded(modelID: modelID, modelFolder: modelFolder)
        } catch {
            activeSynthesisID = nil
            activeRunState = nil
            throw error
        }

        let playbackStrategy = self.playbackStrategy

        activeTask = Task<Void, Never> { [weak self] in
            onEvent(TtsPlaybackStreamEvent(synthesisID: id, event: .started))

            do {
                _ = try await tts.play(
                    text: text,
                    speaker: speaker,
                    language: language,
                    options: GenerationOptions(),
                    playbackStrategy: playbackStrategy,
                    callback: { progress in
                        _ = progress
                        return Task.isCancelled == false
                    },
                    playbackCallback: { samples in
                        guard runState.isActive() else { return }
                        onAmplitude(Self.normalizedAmplitude(for: samples))
                    }
                )

                await self?.finishIfCurrent(
                    id: id,
                    event: .finished,
                    onEvent: onEvent,
                    onAmplitude: onAmplitude
                )
            } catch is CancellationError {
                await self?.finishIfCurrent(
                    id: id,
                    event: .cancelled,
                    onEvent: onEvent,
                    onAmplitude: onAmplitude
                )
            } catch {
                await self?.failIfCurrent(
                    id: id,
                    error: error,
                    onAmplitude: onAmplitude,
                    onFailure: onFailure
                )
            }
        }
    }

    func cancel(id: UUID) async {
        guard activeSynthesisID == id else { return }
        await stopActivePlaybackIfNeeded()
    }

    func setPaused(_ paused: Bool, synthesisID: UUID) async {
        guard activeSynthesisID == synthesisID else { return }
        if paused {
            logger.debug(
                "TTSKit pause requested but not yet supported by underlying playback engine",
                metadata: ["synthesisID": .string(synthesisID.uuidString)]
            )
        }
    }
}

extension TtsKitPlaybackController {
    func prewarm(modelID: String, modelFolder: URL) async throws {
        guard activeSynthesisID == nil else { return }
        _ = try await loadTtsIfNeeded(modelID: modelID, modelFolder: modelFolder)
    }

    func loadTtsIfNeeded(modelID: String, modelFolder: URL) async throws -> TTSKit {
        if let tts, tts.config.modelFolder == modelFolder {
            return tts
        }

        if let loadingTask,
           loadingModelFolder == modelFolder,
           let loadingToken {
            loadingWaiterCount += 1
            do {
                let loaded = try await loadingTask.value
                finishLoadingIfCurrent(token: loadingToken, loaded: loaded)
                return loaded
            } catch {
                handleLoadingWaitFinished(token: loadingToken, error: error)
                throw error
            }
        }

        guard let modelVariant = TTSModelVariant(rawValue: modelID) else {
            throw AppError(
                code: .tts(.misconfigured),
                details: AppErrorDetails([
                    "provider_error": "ttskit_model_variant_invalid",
                    "model_folder": modelFolder.path,
                    "model_id": modelID
                ])
            )
        }

        let token = UUID()
        let task = Task<TTSKit, Error> {
            let config = TTSKitConfig(
                model: modelVariant,
                modelFolder: modelFolder,
                download: false,
                load: true
            )
            config.verbose = false
            return try await TTSKit(config)
        }
        loadingTask = task
        loadingModelFolder = modelFolder
        loadingToken = token
        loadingWaiterCount = 1

        do {
            let loaded = try await task.value
            finishLoadingIfCurrent(token: token, loaded: loaded)
            return loaded
        } catch {
            handleLoadingWaitFinished(token: token, error: error)
            throw error
        }
    }

    private func finishLoadingIfCurrent(token: UUID, loaded: TTSKit) {
        guard loadingToken == token else { return }
        tts = loaded
        loadingTask = nil
        loadingModelFolder = nil
        loadingToken = nil
        loadingWaiterCount = 0
    }

    private func handleLoadingWaitFinished(token: UUID, error: Error) {
        guard loadingToken == token else { return }

        if error is CancellationError {
            loadingWaiterCount = max(loadingWaiterCount - 1, 0)
            if loadingWaiterCount == 0 {
                loadingTask?.cancel()
                loadingTask = nil
                loadingModelFolder = nil
                loadingToken = nil
            }
            return
        }

        loadingTask = nil
        loadingModelFolder = nil
        loadingToken = nil
        loadingWaiterCount = 0
    }

    func stopActivePlaybackIfNeeded() async {
        guard let activeTask else { return }
        self.activeTask = nil
        activeRunState?.deactivate()
        activeRunState = nil

        activeTask.cancel()
        if let tts {
            await tts.audioOutput.stopPlayback(waitForCompletion: false)
        }
        await activeTask.value
    }

    private func finishIfCurrent(
        id: UUID,
        event: TtsPlaybackStreamEvent.Event,
        onEvent: @escaping @Sendable (TtsPlaybackStreamEvent) -> Void,
        onAmplitude: @escaping @Sendable (Double) -> Void
    ) async {
        guard activeSynthesisID == id else { return }
        activeSynthesisID = nil
        activeTask = nil
        activeRunState = nil
        onAmplitude(0)
        onEvent(TtsPlaybackStreamEvent(synthesisID: id, event: event))
    }

    private func failIfCurrent(
        id: UUID,
        error: Error,
        onAmplitude: @escaping @Sendable (Double) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) async {
        guard activeSynthesisID == id else { return }
        logger.error(
            "TTSKit playback failed",
            metadata: [
                "synthesisID": .string(id.uuidString),
                "error": .string(String(describing: error))
            ]
        )
        activeSynthesisID = nil
        activeTask = nil
        activeRunState = nil
        onAmplitude(0)
        onFailure(error)
    }

    static func normalizedAmplitude(for samples: [Float]) -> Double {
        Double(meanAbsolute(for: samples)) * amplitudeMultiplier
    }

    static func meanAbsolute(for samples: [Float]) -> Float {
        guard samples.isEmpty == false else { return 0 }

        let sum = samples.reduce(Float.zero) { partialResult, sample in
            partialResult + abs(sample)
        }
        return sum / Float(samples.count)
    }
}
