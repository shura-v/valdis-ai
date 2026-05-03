import Foundation
import Logging
import TTSKit

final actor TtsKitCapability: TtsCapability {
    struct CurrentPlaybackContext: Sendable {
        let executionToken: UUID
        var task: Task<Void, Never>?
        var audioSessionLease: AppAudioSession.Lease?
    }

    private actor PlaybackStartGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard isOpen == false else { return }
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }

        func open() {
            guard isOpen == false else { return }
            isOpen = true
            let pending = waiters
            waiters.removeAll(keepingCapacity: false)
            for waiter in pending {
                waiter.resume()
            }
        }
    }

    struct ModelService: Sendable {
        var download:
            @Sendable (
                _ variant: TTSModelVariant,
                _ useBackgroundSession: Bool,
                _ progress: @escaping @Sendable (Double) -> Void
            ) async throws -> URL

        init(
            download:
                @escaping @Sendable (
                    _ variant: TTSModelVariant,
                    _ useBackgroundSession: Bool,
                    _ progress: @escaping @Sendable (Double) -> Void
                ) async throws -> URL
        ) {
            self.download = download
        }
    }

    private struct TtsKitModelProvisioning: ModelProvisioning, Sendable {
        private let service: ModelService
        private let logger: Logger

        init(
            service: ModelService,
            logger: Logger
        ) {
            self.service = service
            self.logger = logger
        }

        func downloadModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
            stream(for: request, operation: .download)
        }

        func ensureModelAvailable(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
            stream(for: request, operation: .ensure)
        }

        func pullModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle {
            stream(for: request, operation: .pull)
        }

        private enum Operation: String { case download, ensure, pull }

        private actor TaskHolder {
            private var task: Task<Void, Never>?

            func set(_ task: Task<Void, Never>) {
                self.task = task
            }

            func cancel() {
                task?.cancel()
            }
        }

        private func stream(
            for request: ModelProvisioningRequest,
            operation: Operation
        ) -> ModelProvisioningHandle {
            let taskHolder = TaskHolder()
            let stream = AsyncStream<ProvisionEvent> { continuation in
                let downloadTask = Task<Void, Never> {
                    continuation.yield(.started)
                    do {
                        guard let variant = Self.resolveVariant(from: request) else {
                            throw AppError(
                                code: .tts(.misconfigured),
                                details: AppErrorDetails([
                                    "provider_error": "ttskit_model_variant_invalid",
                                    "model_id": request.modelID
                                ])
                            )
                        }
                        let useBackground = Self.useBackgroundFlag(from: request.metadata)
                        let localURL = try await service.download(variant, useBackground) { fraction in
                            continuation.yield(
                                .progress(
                                    ProvisionProgress(fractionCompleted: fraction)
                                )
                            )
                        }
                        continuation.yield(.completed(ProvisionedModel(location: localURL)))
                    } catch {
                        if TtsKitCapability.isCancellationLikeError(error) {
                            continuation.yield(.cancelled)
                        } else {
                            let appError = AppError.from(error)
                            logger.warning(
                                "TTS provisioning failed",
                                metadata: [
                                    "operation": .string(operation.rawValue),
                                    "error": .string(String(describing: appError))
                                ]
                            )
                            continuation.yield(.failed(appError))
                        }
                    }
                    continuation.finish()
                }
                Task {
                    await taskHolder.set(downloadTask)
                }

                continuation.onTermination = { _ in
                    Task {
                        await taskHolder.cancel()
                    }
                }
            }

            return ModelProvisioningHandle(
                stream: stream,
                cancel: {
                    Task {
                        await taskHolder.cancel()
                    }
                }
            )
        }

        private static func useBackgroundFlag(from metadata: [String: JSONValue]) -> Bool {
            guard let value = metadata["useBackgroundSession"] else { return false }
            switch value {
            case .bool(let flag):
                return flag
            case .string(let string):
                return (string as NSString).boolValue
            default:
                return false
            }
        }

        private static func resolveVariant(from request: ModelProvisioningRequest) -> TTSModelVariant? {
            if let variant = request.variant?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
               let resolved = TTSModelVariant(rawValue: variant) {
                return resolved
            }
            return TTSModelVariant(rawValue: request.modelID)
        }
    }

    private let snapshot: ProviderSnapshot
    private let eventBufferLimit: Int
    private let installables: StorageInstallablesClient
    private let logger = Logger(label: "Capabilities.TtsKitCapability")
    private let playbackStrategy: PlaybackStrategy
    private let provisioning: TtsKitModelProvisioning

    private var continuation: AsyncStream<TtsSessionEvent>.Continuation?
    private var continuationToken: UUID?
    private var hasEmittedConnected = false
    private var pendingEvents: [TtsSessionEvent] = []
    private var tts: TTSKit?
    private var loadingTask: Task<TTSKit, Error>?
    private var loadingModelFolder: URL?
    private var loadingToken: UUID?
    private var loadingWaiterCount = 0
    private var currentPlaybackContext: CurrentPlaybackContext?

    init(
        snapshot: ProviderSnapshot,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        installables: StorageInstallablesClient,
        service: ModelService = .live,
        playbackStrategy: PlaybackStrategy = .auto
    ) {
        self.snapshot = snapshot
        self.eventBufferLimit = eventBufferLimit
        self.installables = installables
        self.provisioning = TtsKitModelProvisioning(
            service: service,
            logger: logger
        )
        self.playbackStrategy = playbackStrategy
    }

    nonisolated var modelProvisioning: ModelProvisioning? { provisioning }
    nonisolated var supportsPause: Bool { false }
    nonisolated func supportedLanguages() async -> [String]? { TtsKitVoiceCatalog.supportedLanguages }

    nonisolated func listModels(_ request: TtsModelListRequest) async throws {
        try await performListVoices(request)
    }

    nonisolated func prewarm(_ request: TtsPrewarmRequest) async throws {
        try await performPrewarm(request)
    }

    nonisolated func startSynthesis(_ request: TtsSynthesisRequest) async throws {
        try await performStartSynthesis(request)
    }

    nonisolated func cancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try await performCancelSynthesis(cancellation)
    }

    nonisolated func setOutputPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try await performSetPaused(paused, synthesisID: synthesisID)
    }

    nonisolated func events() -> AsyncStream<TtsSessionEvent> {
        AsyncStream(
            bufferingPolicy: .bufferingOldest(eventBufferLimit)
        ) { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.install(continuation: continuation)
            }
        }
    }
}

extension TtsKitCapability.ModelService {
    static let live = Self(
        download: { variant, useBackgroundSession, progress in
            let base = AppStoragePaths.installablesRootURL(
                capability: .tts,
                providerKind: .ttsKit
            )
            return try await TTSKit.download(
                variant: variant,
                downloadBase: base,
                useBackgroundSession: useBackgroundSession
            ) { downloadProgress in
                progress(downloadProgress.fractionCompleted)
            }
        }
    )
}

extension TtsKitCapability {
    fileprivate func performListVoices(_ request: TtsModelListRequest) async throws {
        try Task.checkCancellation()
        emit(
            .voiceListResponse(
                TtsVoiceListResponseEvent(
                    requestID: request.requestID,
                    voices: TtsKitVoiceCatalog.voices
                )
            )
        )
    }

    fileprivate func performPrewarm(_ request: TtsPrewarmRequest) async throws {
        try Task.checkCancellation()
        guard let modelURL = await installables.localURL(.tts, .ttsKit, request.modelID) else {
            return
        }

        let modelFolder = try resolveModelFolder(modelURL, modelID: request.modelID)
        do {
            guard currentPlaybackContext == nil else { return }
            _ = try await loadTtsIfNeeded(modelID: request.modelID, modelFolder: modelFolder)
        } catch {
            throw mapPrewarmError(error, modelID: request.modelID)
        }
    }

    fileprivate func performStartSynthesis(_ request: TtsSynthesisRequest) async throws {
        try Task.checkCancellation()
        let voiceID = request.params?.voiceID?.nonEmpty ?? request.modelID.nonEmpty
        guard let voiceID else {
            throw AppError(code: .tts(.voiceNotSelected))
        }
        guard let speaker = TtsKitVoiceCatalog.resolveVoiceID(voiceID) else {
            throw AppError(
                code: .tts(.voiceUnavailable),
                details: AppErrorDetails([
                    "provider_error": "ttskit_voice_unavailable",
                    "provider_kind": snapshot.kind.rawValue,
                    "voice_id": voiceID
                ])
            )
        }
        guard let language = TtsKitVoiceCatalog.resolveLanguageCode(request.languageCode) else {
            throw AppError(
                code: .tts(.misconfigured),
                details: AppErrorDetails([
                    "provider_error": "ttskit_language_invalid",
                    "provider_kind": snapshot.kind.rawValue,
                    "language_code": request.languageCode ?? "nil"
                ])
            )
        }

        let modelFolder = try await requireInstalledModelFolder(modelID: request.modelID.nonEmpty)
        currentPlaybackContext = CurrentPlaybackContext(
            executionToken: UUID(),
            task: nil,
            audioSessionLease: nil
        )

        do {
            let tts = try await loadTtsIfNeeded(modelID: request.modelID, modelFolder: modelFolder)
            guard let playbackContext = currentPlaybackContext else {
                return
            }
            tts.audioOutput.setOutputSuppressed(false)
            let executionToken = playbackContext.executionToken
            let audioSessionLease = try await self.preparePlaybackAudioSessionIfNeeded()
            guard currentPlaybackContext?.executionToken == executionToken else {
                await AppAudioSession.release(audioSessionLease)
                return
            }

            let playbackStrategy = self.playbackStrategy
            let synthesisID = request.synthesisID
            let startGate = PlaybackStartGate()
            let playbackTask = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await startGate.wait()
                guard Task.isCancelled == false else { return }
                await self.emit(.playback(TtsPlaybackStreamEvent(synthesisID: synthesisID, event: .started)))

                do {
                    _ = try await tts.play(
                        text: request.text,
                        speaker: speaker,
                        language: language,
                        options: GenerationOptions(),
                        playbackStrategy: playbackStrategy,
                        callback: { _ in
                            return Task.isCancelled == false
                        },
                        playbackCallback: { [weak self] samples in
                            Task { [weak self] in
                                await self?.emit(.amplitude(Self.normalizedAmplitude(for: samples)))
                            }
                        }
                    )
                    await self.finishPlaybackIfCurrent(
                        synthesisID: synthesisID,
                        executionToken: executionToken,
                        event: .finished
                    )
                } catch {
                    if Self.isCancellationLikeError(error) {
                        await self.finishPlaybackIfCurrent(
                            synthesisID: synthesisID,
                            executionToken: executionToken,
                            event: .cancelled
                        )
                        return
                    }
                    await self.failPlaybackIfCurrent(
                        synthesisID: synthesisID,
                        executionToken: executionToken,
                        error: error,
                        voiceID: voiceID
                    )
                }
            }
            guard var updatedPlaybackContext = currentPlaybackContext,
                  updatedPlaybackContext.executionToken == executionToken else {
                playbackTask.cancel()
                await AppAudioSession.release(audioSessionLease)
                await startGate.open()
                await playbackTask.value
                return
            }
            updatedPlaybackContext.task = playbackTask
            updatedPlaybackContext.audioSessionLease = audioSessionLease
            currentPlaybackContext = updatedPlaybackContext
            await startGate.open()
        } catch {
            if currentPlaybackContext != nil {
                let context = clearCurrentPlaybackContext()
                if let lease = context?.audioSessionLease {
                    await AppAudioSession.release(lease)
                }
            }
            if Self.isCancellationLikeError(error) {
                throw error
            }
            logger.error(
                "Failed to start TTSKit synthesis",
                metadata: [
                    "providerKind": .string(snapshot.kind.rawValue),
                    "synthesisID": .string(request.synthesisID.uuidString),
                    "voiceID": .string(voiceID),
                    "error": .string(String(describing: error))
                ]
            )
            if let appError = error as? AppError {
                throw appError
            }
            throw AppError.from(error)
        }
    }

    fileprivate func preparePlaybackAudioSessionIfNeeded() async throws -> AppAudioSession.Lease {
        try await AppAudioSession.acquire(mode: .playback)
    }

    fileprivate func performCancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        guard currentPlaybackContext != nil else { return }
        if currentPlaybackContext?.task == nil {
            let context = clearCurrentPlaybackContext()
            if let lease = context?.audioSessionLease {
                await AppAudioSession.release(lease)
            }
            emit(.amplitude(0))
            emit(.playback(TtsPlaybackStreamEvent(synthesisID: cancellation.synthesisID, event: .cancelled)))
            return
        }
        await stopCurrentPlaybackIfNeeded()
        emit(.amplitude(0))
        emit(.playback(TtsPlaybackStreamEvent(synthesisID: cancellation.synthesisID, event: .cancelled)))
    }

    fileprivate func performSetPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try Task.checkCancellation()
        guard currentPlaybackContext != nil else { return }
        if paused {
            logger.debug(
                "TTSKit pause requested but not yet supported by underlying playback engine",
                metadata: ["synthesisID": .string(synthesisID.uuidString)]
            )
        }
    }

    fileprivate func install(continuation: AsyncStream<TtsSessionEvent>.Continuation) {
        let token = UUID()
        continuationToken = token
        self.continuation = continuation
        continuation.onTermination = { [weak self, token] _ in
            guard let self else { return }
            Task {
                await handleTermination(for: token)
            }
        }

        if hasEmittedConnected == false {
            continuation.yield(.connected)
            hasEmittedConnected = true
        }

        if pendingEvents.isEmpty == false {
            let events = pendingEvents
            pendingEvents.removeAll(keepingCapacity: true)
            for event in events {
                continuation.yield(event)
            }
        }
    }

    fileprivate func emit(_ event: TtsSessionEvent) {
        if let continuation {
            continuation.yield(event)
            return
        }

        pendingEvents.append(event)
        if pendingEvents.count > eventBufferLimit {
            pendingEvents.removeFirst(pendingEvents.count - eventBufferLimit)
        }
    }

    fileprivate func handleTermination(for token: UUID) {
        guard token == continuationToken else { return }
        continuation = nil
        continuationToken = nil
        hasEmittedConnected = false
        pendingEvents.removeAll(keepingCapacity: true)
    }

    fileprivate func mapPrewarmError(_ error: Error, modelID: String) -> AppError {
        if let appError = error as? AppError {
            return appError
        }

        var appError = AppError.from(error)
        appError.code = .tts(.prewarmFailed)
        appError.details = AppErrorDetails([
            "provider_error": "ttskit_prewarm_failed",
            "provider_kind": snapshot.kind.rawValue,
            "model_id": modelID
        ])
        return appError
    }

    fileprivate func requireInstalledModelFolder(modelID: String?) async throws -> URL {
        let modelID = modelID?.nonEmpty ?? TTSModelVariant.defaultForCurrentPlatform.rawValue
        guard TTSModelVariant(rawValue: modelID) != nil else {
            throw AppError(
                code: .tts(.misconfigured),
                details: AppErrorDetails([
                    "provider_error": "ttskit_model_variant_invalid",
                    "provider_kind": snapshot.kind.rawValue,
                    "model_id": modelID
                ])
            )
        }
        guard let modelURL = await installables.localURL(.tts, .ttsKit, modelID) else {
            throw AppError(
                code: .tts(.modelNotInstalled),
                details: AppErrorDetails([
                    "provider_error": "ttskit_model_not_installed",
                    "provider_kind": snapshot.kind.rawValue,
                    "model_id": modelID
                ])
            )
        }

        return try resolveModelFolder(modelURL, modelID: modelID)
    }

    fileprivate func resolveModelFolder(_ localURL: URL, modelID: String) throws -> URL {
        let candidateURL = localURL.standardizedFileURL.resolvingSymlinksInPath()
        let values = try candidateURL.resourceValues(forKeys: [.isDirectoryKey])
        guard values.isDirectory == true else {
            throw AppError(
                code: .tts(.modelNotInstalled),
                details: AppErrorDetails([
                    "provider_error": "ttskit_model_path_invalid",
                    "provider_kind": snapshot.kind.rawValue,
                    "model_id": modelID,
                    "path": candidateURL.path
                ])
            )
        }

        return candidateURL
    }

    fileprivate func loadTtsIfNeeded(modelID: String, modelFolder: URL) async throws -> TTSKit {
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
            config.preserveExistingAudioSession = true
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

    fileprivate func finishLoadingIfCurrent(token: UUID, loaded: TTSKit) {
        guard loadingToken == token else { return }
        tts = loaded
        loadingTask = nil
        loadingModelFolder = nil
        loadingToken = nil
        loadingWaiterCount = 0
    }

    fileprivate func handleLoadingWaitFinished(token: UUID, error: Error) {
        guard loadingToken == token else { return }

        if Self.isCancellationLikeError(error) {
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

    fileprivate func stopCurrentPlaybackIfNeeded() async {
        let playbackContext = clearCurrentPlaybackContext()
        let playbackTask = playbackContext?.task
        if let lease = playbackContext?.audioSessionLease {
            await AppAudioSession.release(lease)
        }

        playbackTask?.cancel()
        if let tts {
            await tts.audioOutput.stopPlayback(waitForCompletion: false)
        }
        await playbackTask?.value
    }

    fileprivate func finishPlaybackIfCurrent(
        synthesisID: UUID,
        executionToken: UUID,
        event: TtsPlaybackStreamEvent.Event
    ) async {
        guard currentPlaybackContext?.executionToken == executionToken else { return }
        let context = clearCurrentPlaybackContext()
        if let lease = context?.audioSessionLease {
            await AppAudioSession.release(lease)
        }
        emit(.amplitude(0))
        emit(.playback(TtsPlaybackStreamEvent(synthesisID: synthesisID, event: event)))
    }

    fileprivate func failPlaybackIfCurrent(
        synthesisID: UUID,
        executionToken: UUID,
        error: Error,
        voiceID: String
    ) async {
        guard currentPlaybackContext?.executionToken == executionToken else { return }
        logger.error(
            "TTSKit raw playback failure",
            metadata: [
                "providerKind": .string(snapshot.kind.rawValue),
                "synthesisID": .string(synthesisID.uuidString),
                "voiceID": .string(voiceID),
                "errorType": .string(String(reflecting: type(of: error))),
                "error": .string(String(describing: error))
            ]
        )
        let context = clearCurrentPlaybackContext()
        if let lease = context?.audioSessionLease {
            await AppAudioSession.release(lease)
        }
        let appError = AppError.from(error)
        emit(.amplitude(0))
        emit(
            .error(
                appError.realtimePayload(
                    extraDetails: [
                        "providerKind": snapshot.kind.rawValue,
                        "synthesisID": synthesisID.uuidString,
                        "voiceID": voiceID
                    ]
                )
            )
        )
    }

    @discardableResult
    fileprivate func clearCurrentPlaybackContext() -> CurrentPlaybackContext? {
        let context = currentPlaybackContext
        currentPlaybackContext = nil
        return context
    }

    nonisolated static func isCancellationLikeError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    nonisolated static func normalizedAmplitude(for samples: [Float]) -> Double {
        Double(meanAbsolute(for: samples))
    }

    nonisolated static func meanAbsolute(for samples: [Float]) -> Float {
        guard samples.isEmpty == false else { return 0 }

        let sum = samples.reduce(0) { partialResult, sample in
            partialResult + abs(sample)
        }
        return sum / Float(samples.count)
    }
}
