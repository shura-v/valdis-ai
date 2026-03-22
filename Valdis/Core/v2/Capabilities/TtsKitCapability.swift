import Foundation
import Logging
import TTSKit

final actor TtsKitCapability: TtsCapability {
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
                    } catch is CancellationError {
                        continuation.yield(.cancelled)
                    } catch {
                        if Self.isCancellationError(error) {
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

        private static func isCancellationError(_ error: Error) -> Bool {
            if error is CancellationError {
                return true
            }
            if let urlError = error as? URLError, urlError.code == .cancelled {
                return true
            }
            let nsError = error as NSError
            return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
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
    private let provisioning: TtsKitModelProvisioning
    private let playback: TtsKitPlaybackController

    private var continuation: AsyncStream<TtsSessionEvent>.Continuation?
    private var continuationToken: UUID?
    private var hasEmittedConnected = false
    private var pendingEvents: [TtsSessionEvent] = []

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
        self.playback = TtsKitPlaybackController(
            playbackStrategy: playbackStrategy
        )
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
            try await TTSKit.download(
                variant: variant,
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
            try await playback.prewarm(modelID: request.modelID, modelFolder: modelFolder)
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

        let eventHandler = makePlaybackEventHandler()
        let amplitudeHandler = makeAmplitudeHandler()
        let modelFolder = try await requireInstalledModelFolder(modelID: request.modelID.nonEmpty)

        do {
            try await playback.start(
                id: request.synthesisID,
                modelID: request.modelID,
                modelFolder: modelFolder,
                text: request.text,
                speaker: speaker,
                language: language,
                onEvent: eventHandler,
                onAmplitude: amplitudeHandler,
                onFailure: makeFailureHandler(voiceID: voiceID)
            )
        } catch {
            logger.error(
                "Failed to start TTSKit synthesis",
                metadata: [
                    "providerKind": .string(snapshot.kind.rawValue),
                    "synthesisID": .string(request.synthesisID.uuidString),
                    "voiceID": .string(voiceID),
                    "error": .string(String(describing: error))
                ]
            )
            throw mapPlaybackError(error, voiceID: voiceID)
        }
    }

    fileprivate func performCancelSynthesis(_ cancellation: TtsSynthesisCancellation) async throws {
        try Task.checkCancellation()
        await playback.cancel(id: cancellation.synthesisID)
    }

    fileprivate func performSetPaused(_ paused: Bool, synthesisID: UUID) async throws {
        try Task.checkCancellation()
        await playback.setPaused(paused, synthesisID: synthesisID)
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

    fileprivate func makePlaybackEventHandler() -> @Sendable (TtsPlaybackStreamEvent) -> Void {
        { [weak self] event in
            Task { [weak self] in
                await self?.emit(.playback(event))
            }
        }
    }

    fileprivate func makeAmplitudeHandler() -> @Sendable (Double) -> Void {
        { [weak self] level in
            Task { [weak self] in
                await self?.emit(.amplitude(level))
            }
        }
    }

    fileprivate func makeFailureHandler(
        voiceID: String
    ) -> @Sendable (Error) -> Void {
        { [weak self] error in
            Task { [weak self] in
                guard let self else { return }
                let appError = await self.mapPlaybackError(error, voiceID: voiceID)
                await self.emit(
                    .error(
                        appError.realtimePayload(
                            extraDetails: [
                                "providerKind": self.snapshot.kind.rawValue,
                                "voiceID": voiceID
                            ]
                        )
                    )
                )
            }
        }
    }

    fileprivate func mapPlaybackError(_ error: Error, voiceID: String) -> AppError {
        if let appError = error as? AppError {
            return appError
        }

        if error is CancellationError {
            return AppError(
                code: .tts(.transportDisconnected),
                details: AppErrorDetails([
                    "provider_error": "ttskit_playback_cancelled",
                    "provider_kind": snapshot.kind.rawValue,
                    "voice_id": voiceID
                ])
            )
        }

        var appError = AppError.from(error)
        appError.code = .tts(.transportError)
        appError.details = AppErrorDetails([
            "provider_error": "ttskit_playback_failed",
            "provider_kind": snapshot.kind.rawValue,
            "voice_id": voiceID
        ])
        return appError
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
}

private actor TtsKitPlaybackController {
    private let playbackStrategy: PlaybackStrategy
    private let logger = Logger(label: "Capabilities.TtsKitPlaybackController")

    private var tts: TTSKit?
    private var loadingTask: Task<TTSKit, Error>?
    private var loadingModelFolder: URL?
    private var loadingToken: UUID?
    private var loadingWaiterCount = 0
    private var activeSynthesisID: UUID?
    private var activeTask: Task<Void, Never>?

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
        let tts: TTSKit
        do {
            tts = try await loadTtsIfNeeded(modelID: modelID, modelFolder: modelFolder)
        } catch {
            activeSynthesisID = nil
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
                        if Task.isCancelled {
                            return false
                        }
                        return true
                    },
                    playbackCallback: { samples in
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

private extension TtsKitPlaybackController {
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
        onAmplitude(0)
        onFailure(error)
    }

    static func normalizedAmplitude(for samples: [Float]) -> Double {
        Double(meanAbsolute(for: samples))
    }

    static func meanAbsolute(for samples: [Float]) -> Float {
        guard samples.isEmpty == false else { return 0 }

        let sum = samples.reduce(Float.zero) { partialResult, sample in
            partialResult + abs(sample)
        }
        return sum / Float(samples.count)
    }
}
