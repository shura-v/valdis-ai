import Foundation
import Logging
import WhisperKit

final actor WhisperSttCapability: SttCapability {
    struct ModelService: Sendable {
        var loadSupport: @Sendable () async throws -> STTModelSupport
        var download:
            @Sendable (
                _ variant: String,
                _ useBackgroundSession: Bool,
                _ progress: @escaping @Sendable (Double) -> Void
            ) async throws -> URL

        init(
            loadSupport: @escaping @Sendable () async throws -> STTModelSupport,
            download:
                @escaping @Sendable (
                    _ variant: String,
                    _ useBackgroundSession: Bool,
                    _ progress: @escaping @Sendable (Double) -> Void
                ) async throws -> URL
        ) {
            self.loadSupport = loadSupport
            self.download = download
        }
    }

    private struct LogMetadataContext: Sendable {
        let snapshot: ProviderSnapshot

        init(snapshot: ProviderSnapshot) {
            self.snapshot = snapshot
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            metadata["providerKind"] = .string(snapshot.kind.rawValue)
            metadata["connectionType"] = .string(snapshot.connectionType.rawValue)
            if snapshot.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(snapshot.baseURL)
            }
            return metadata
        }
    }

    private struct WhisperModelProvisioning: ModelProvisioning, Sendable {
        private let service: ModelService
        private let logger: Logger

        init(service: ModelService, logger: Logger) {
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
                        let useBackground = Self.useBackgroundFlag(from: request.metadata)
                        let variant = request.variant ?? request.modelID
                        let url = try await service.download(variant, useBackground) { fraction in
                            let progress = ProvisionProgress(fractionCompleted: fraction)
                            continuation.yield(.progress(progress))
                        }
                        continuation.yield(.completed(ProvisionedModel(location: url)))
                    } catch is CancellationError {
                        continuation.yield(.cancelled)
                    } catch {
                        if Self.isCancellationError(error) {
                            continuation.yield(.cancelled)
                        } else {
                            let appError = AppError.from(error)
                            logger.warning(
                                "Provisioning failed",
                                metadata: [
                                    "operation": .string(operation.rawValue),
                                    "error": .string(String(describing: appError)),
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

    }

    private let snapshot: ProviderSnapshot
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Capabilities.WhisperSttCapability")
    private let service: ModelService
    private let provisioning: WhisperModelProvisioning
    private let transcriber: WhisperTranscriberClient
    private let installables: StorageInstallablesClient
    private static let supportedLanguageCodes: [String] = {
        var seen = Set<String>()
        var list: [String] = []
        for (_, code) in Constants.languages {
            let normalized = WhisperSttCapability.baseLanguage(code)
            if seen.insert(normalized).inserted {
                list.append(normalized)
            }
        }
        return list
    }()

    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var continuationToken: UUID?
    private var hasEmittedConnected = false
    private var pendingEvents: [SttSessionEvent] = []
    private var isTranscribing = false
    private var transcriptionTask: Task<Void, Never>?
    private var transcriptionGeneration: UInt64 = 0

    init(
        snapshot: ProviderSnapshot,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: ModelService = .live,
        transcriber: WhisperTranscriberClient? = nil,
        installables: StorageInstallablesClient
    ) {
        self.snapshot = snapshot
        self.eventBufferLimit = eventBufferLimit
        self.service = service
        provisioning = WhisperModelProvisioning(service: service, logger: logger)
        let transcriberLogger = Logger(label: "Capabilities.WhisperSttCapability.Transcriber")
        self.transcriber = transcriber ?? WhisperTranscriberClient.live(logger: transcriberLogger)
        self.installables = installables
    }

    deinit {
        transcriptionTask?.cancel()
    }

    nonisolated var modelProvisioning: ModelProvisioning? { provisioning }
    nonisolated var supportedLanguages: [String]? { Self.supportedLanguageCodes }

    nonisolated func health(resourceID: String) async throws -> SttResourceHealth {
        try await performHealth(resourceID: resourceID)
    }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        try await performListModels(request)
    }

    nonisolated func startTranscribe(_ command: SttStartCommand) async throws {
        try await performStartTranscribe(command)
    }

    nonisolated func endTranscribe() async {
        await performEndTranscribe()
    }

    nonisolated func pauseTranscribe() async throws {
        try await performPauseTranscribe()
    }

    nonisolated func resumeTranscribe() async throws {
        try await performResumeTranscribe()
    }

    nonisolated func setInputSuppressed(_ isSuppressed: Bool) async {
        await performSetInputSuppressed(isSuppressed)
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream(
            bufferingPolicy: .bufferingOldest(eventBufferLimit)
        ) { continuation in
            Task<Void, Never> { [weak self, continuation] in
                await self?.install(continuation: continuation)
            }
        }
    }
}

extension WhisperSttCapability {
    private static func baseLanguage(_ code: String) -> String {
        let lowered = code.lowercased()
        if let dash = lowered.firstIndex(of: "-") {
            return String(lowered[..<dash])
        }
        return lowered
    }

    fileprivate func performListModels(_ request: SttModelListRequest) async throws {
        try Task.checkCancellation()
        do {
            let support = try await service.loadSupport()
            let response = SttModelSupportResponseEvent(
                requestID: request.requestID,
                support: support
            )
            emit(.modelSupportResponse(response))
        } catch {
            logger.error(
                "Failed to load Whisper model support",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }
    }

    fileprivate func performHealth(resourceID: String) async throws -> SttResourceHealth {
        try Task.checkCancellation()
        guard snapshot.storageKind == .appSupport else {
            throw AppError(
                code: .stt(.capabilityUnavailable),
                details: AppErrorDetails([
                    "provider_kind": snapshot.kind.rawValue,
                    "storage_kind": snapshot.storageKind.rawValue,
                    "expected_storage_kind": StorageKind.appSupport.rawValue,
                ])
            )
        }

        let installable = await installables.snapshot(.stt, snapshot.kind, resourceID)
        if installable?.isComplete == true,
           let localURL = await installables.localURL(.stt, snapshot.kind, resourceID),
           localURL.size() > 0 {
            return .ready
        }

        do {
            try Task.checkCancellation()
            let remoteModels = try await service.loadSupport().supportedModels
            try Task.checkCancellation()
            return remoteModels.contains(resourceID) ? .requiresProvisioning : .unavailable
        } catch is CancellationError {
            throw CancellationError()
        } catch let appError as AppError {
            throw appError
        } catch {
            throw AppError.from(error)
        }
    }

    fileprivate func performSetInputSuppressed(_ isSuppressed: Bool) async {
        await transcriber.setInputSuppressed(isSuppressed)
    }

    fileprivate func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
        let token = UUID()
        continuationToken = token
        self.continuation = continuation
        continuation.onTermination = { [weak self, token] _ in
            Task<Void, Never> { [weak self] in
                await self?.handleTermination(for: token)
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

    fileprivate func emit(_ event: SttSessionEvent) {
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

    fileprivate func performStartTranscribe(_ command: SttStartCommand) async throws {
        try Task.checkCancellation()
        guard isTranscribing == false else {
            throw AppError(code: .stt(.recordingAlreadyRunning))
        }

        let request = command.request
        let configuration = try configuration(for: request)
        let modelID = configuration.modelID
        let installableSnapshot = await installables.snapshot(.stt, .whisper, modelID)
        guard let modelURL = await installables.localURL(.stt, .whisper, modelID) else {
            throw AppError(code: .stt(.modelNotInstalled))
        }
        let modelFolder = modelURL
        let generation = command.generation
        var transcriberToken: UUID?
        transcriptionGeneration = generation
        isTranscribing = true
        logger.info(
            "Starting Whisper transcription",
            metadata: [
                "modelID": .string(modelID),
                "language": .string(configuration.languageCode ?? "auto"),
                "localPath": .string(installableSnapshot?.localPath ?? ""),
                "localURL": .string(modelURL.path),
                "modelFolder": .string(modelFolder.path),
            ]
        )

        do {
            try Task.checkCancellation()
            guard await AudioProcessor.requestRecordPermission() else {
                throw AppError(code: .stt(.microphonePermissionDenied))
            }
            try Task.checkCancellation()
            guard generation == transcriptionGeneration else {
                throw CancellationError()
            }
            let session = try await transcriber.startRecording(
                WhisperTranscriberClient.Configuration(
                    modelID: modelID,
                    languageCode: configuration.languageCode,
                    modelFolder: modelFolder
                )
            )
            transcriberToken = session.token
            try Task.checkCancellation()
            guard generation == transcriptionGeneration else {
                throw CancellationError()
            }
            transcriptionTask = Task<Void, Never> { [weak self] in
                await self?.consumeTranscription(events: session.events, generation: generation)
            }
        } catch is CancellationError {
            if generation == transcriptionGeneration {
                isTranscribing = false
                transcriptionTask = nil
                await transcriber.stopRecording(nil)
            } else if let transcriberToken {
                await transcriber.stopRecording(transcriberToken)
            }
            throw CancellationError()
        } catch let appError as AppError {
            if generation == transcriptionGeneration {
                isTranscribing = false
                transcriptionTask = nil
                await transcriber.stopRecording(nil)
            } else if let transcriberToken {
                await transcriber.stopRecording(transcriberToken)
            }
            let payload = makeErrorPayload(
                appError,
                extra: [
                    "reason": String(describing: appError),
                    "app_error_code": appError.code.stableCode,
                ]
            )
            emit(.error(payload))
            throw appError
        } catch let whisperError as WhisperError {
            if generation == transcriptionGeneration {
                isTranscribing = false
                transcriptionTask = nil
                await transcriber.stopRecording(nil)
            } else if let transcriberToken {
                await transcriber.stopRecording(transcriberToken)
            }
            let appError = mapWhisperError(whisperError)
            let payload = makeErrorPayload(
                appError,
                extra: [
                    "reason": String(describing: whisperError),
                    "app_error_code": appError.code.stableCode,
                ]
            )
            emit(.error(payload))
            throw appError
        } catch {
            if generation == transcriptionGeneration {
                isTranscribing = false
                transcriptionTask = nil
                await transcriber.stopRecording(nil)
            } else if let transcriberToken {
                await transcriber.stopRecording(transcriberToken)
            }
            let appError = AppError.from(error)
            logger.error(
                "Failed to start Whisper transcription",
                metadata: [
                    "error": .string(String(describing: appError)),
                ]
            )
            let payload = makeErrorPayload(
                appError,
                extra: [
                    "reason": String(describing: error),
                    "app_error_code": appError.code.stableCode,
                ]
            )
            emit(.error(payload))
            throw appError
        }
    }

    fileprivate func performEndTranscribe() async {
        guard isTranscribing else { return }

        logger.info("Stopping Whisper transcription")
        transcriptionGeneration &+= 1
        let currentTask = transcriptionTask
        currentTask?.cancel()
        await transcriber.stopRecording(nil)
        await currentTask?.value
        transcriptionTask = nil
        isTranscribing = false
    }

    fileprivate func performPauseTranscribe() async throws {
        try Task.checkCancellation()
        guard isTranscribing else {
            throw AppError(code: .stt(.transcriptionNotFound))
        }
        logger.info("Pausing Whisper transcription")
        await transcriber.pauseRecording()
    }

    fileprivate func performResumeTranscribe() async throws {
        try Task.checkCancellation()
        guard isTranscribing else {
            throw AppError(code: .stt(.transcriptionNotFound))
        }
        logger.info("Resuming Whisper transcription")
        try await transcriber.resumeRecording()
    }

    fileprivate struct StartConfiguration: Equatable, Sendable {
        var modelID: String
        var languageCode: String?
    }

    fileprivate func configuration(for request: SttTranscriptionRequest) throws -> StartConfiguration {
        return StartConfiguration(
            modelID: request.modelID,
            languageCode: AppLanguage.normalizedSettingsLanguageIdentifier(request.languageCode.nonEmpty)
        )
    }

    fileprivate func consumeTranscription(
        events: AsyncStream<TranscriptionEvent>,
        generation: UInt64
    ) async {
        for await event in events {
            guard Task.isCancelled == false else { break }
            let shouldContinue = await handleTranscriptionEvent(event, generation: generation)
            if shouldContinue == false {
                break
            }
        }
        await finalizeTranscription(generation: generation)
    }

    @discardableResult
    fileprivate func handleTranscriptionEvent(
        _ event: TranscriptionEvent,
        generation: UInt64
    ) async -> Bool {
        switch event {
        case .transcriptedSegments:
            emit(.transcription(SttTranscriptionStreamEvent(generation: generation, payload: event)))
            return true
        case .error(let error):
            emit(.transcription(SttTranscriptionStreamEvent(generation: generation, payload: .error(error))))
            await transcriber.stopRecording(nil)
            return false
        default:
            emit(.transcription(SttTranscriptionStreamEvent(generation: generation, payload: event)))
            return true
        }
    }

    fileprivate func finalizeTranscription(generation: UInt64) async {
        guard generation == transcriptionGeneration else { return }
        guard isTranscribing || transcriptionTask != nil else { return }
        logger.info("Whisper transcription finished")
        transcriptionTask = nil
        isTranscribing = false
    }

    fileprivate func mapWhisperError(_ error: WhisperError) -> AppError {
        switch error {
        case let .tokenizerUnavailable(message):
            return AppError(
                code: .stt(.tokenizerUnavailable),
                details: AppErrorDetails(["reason": message])
            )
        case let .modelsUnavailable(message):
            return AppError(
                code: .stt(.modelNotInstalled),
                details: AppErrorDetails(["reason": message])
            )
        case let .microphoneUnavailable(message):
            return AppError(
                code: .stt(.microphoneUnavailable),
                details: AppErrorDetails(["reason": message])
            )
        case let .initializationError(message):
            return AppError(
                code: .stt(.modelNotInstalled),
                details: AppErrorDetails(["reason": message])
            )
        case let .audioProcessingFailed(message),
             let .decodingLogitsFailed(message),
             let .segmentingFailed(message),
             let .loadAudioFailed(message),
             let .prepareDecoderInputsFailed(message),
             let .transcriptionFailed(message),
             let .decodingFailed(message):
            return AppError(
                code: .stt(.transcriptionFailed),
                details: AppErrorDetails(["reason": message])
            )
        }
    }

    fileprivate func makeErrorPayload(
        _ appError: AppError,
        extra: [String: String] = [:]
    ) -> RealtimeErrorPayload {
        var details: [String: String] = [
            "providerId": snapshot.id.uuidString,
            "providerKind": snapshot.kind.rawValue,
        ]
        extra.forEach { details[$0.key] = $0.value }
        return appError.realtimePayload(extraDetails: details)
    }

}

extension WhisperSttCapability.ModelService {
    private struct ConfirmedRemoteModelSupportConfig: Decodable, Sendable {
        let deviceSupports: [DeviceSupport]

        private enum CodingKeys: String, CodingKey {
            case deviceSupports = "device_support"
        }

        func support(for deviceIdentifier: String) -> STTModelSupport {
            var bestMatch: (support: DeviceSupport, prefixLength: Int)?
            for support in deviceSupports {
                for identifier in support.identifiers where deviceIdentifier.hasPrefix(identifier) {
                    if bestMatch == nil || identifier.count > bestMatch!.prefixLength {
                        bestMatch = (support, identifier.count)
                    }
                }
            }

            if let bestMatch {
                let models = bestMatch.support.models
                let defaultModel = models.supported.contains(models.default)
                    ? models.default
                    : models.supported.first ?? ""
                return STTModelSupport(
                    defaultModel: defaultModel,
                    supportedModels: models.supported
                )
            }

            var seen = Set<String>()
            let supported = deviceSupports
                .flatMap(\.models.supported)
                .filter { seen.insert($0).inserted }
            let defaultModel = supported.contains("openai_whisper-base")
                ? "openai_whisper-base"
                : supported.first ?? ""
            return STTModelSupport(
                defaultModel: defaultModel,
                supportedModels: supported
            )
        }
    }

    static var live: Self {
        Self(
            loadSupport: {
                let base = AppStoragePaths.installablesRootURL(
                    capability: .stt,
                    providerKind: .whisper
                )
                let hubAPI = HubApiWrapper(downloadBase: base)
                let repository = HubApiWrapper.Repo(id: "argmaxinc/whisperkit-coreml")
                let configName = Constants.defaultRemoteConfigName

                do {
                    let files = try await hubAPI.getFilenames(
                        from: repository,
                        matching: [configName]
                    )
                    guard let configFile = files.first else {
                        throw AppError(
                            code: .stt(.capabilityUnavailable),
                            details: AppErrorDetails(["remote_catalog": configName])
                        )
                    }
                    let location = try await hubAPI.snapshot(
                        from: repository,
                        matching: [configFile]
                    )
                    let data = try Data(contentsOf: location.appendingPathComponent(configFile))
                    let config = try JSONDecoder().decode(
                        ConfirmedRemoteModelSupportConfig.self,
                        from: data
                    )
                    return config.support(for: WhisperKit.deviceName())
                } catch let appError as AppError {
                    throw appError
                } catch {
                    throw AppError.from(error)
                }
            },
            download: { variant, useBackgroundSession, progress in
                let logger = Logger(label: "Capabilities.WhisperSttCapability.Download")
                let base = AppStoragePaths.installablesRootURL(
                    capability: .stt,
                    providerKind: .whisper
                )
                let location = try await WhisperKit.download(
                    variant: variant,
                    downloadBase: base,
                    useBackgroundSession: useBackgroundSession
                ) { downloadProgress in
                    let fraction = downloadProgress.fractionCompleted
                    Task<Void, Never> { @MainActor in
                        progress(fraction)
                    }
                }
                logger.info(
                    "Whisper model downloaded",
                    metadata: [
                        "variant": .string(variant),
                        "location": .string(location.path),
                        "downloadBase": .string(base.path)
                    ]
                )
                return location
            }
        )
    }
}
