import Foundation
import Logging
import WhisperKit

final actor WhisperSttCapability: SttCapability {
    struct ModelService: Sendable {
        var loadSupport: @Sendable () async throws -> STTModelSupport
        var download: @Sendable (
            _ variant: String,
            _ useBackgroundSession: Bool,
            _ progress: @escaping @Sendable (Double) -> Void
        ) async throws -> URL

        init(
            loadSupport: @escaping @Sendable () async throws -> STTModelSupport,
            download: @escaping @Sendable (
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

        func downloadModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
            stream(for: request, operation: .download)
        }

        func ensureModelAvailable(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
            stream(for: request, operation: .ensure)
        }

        func pullModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
            stream(for: request, operation: .pull)
        }

        private enum Operation: String { case download, ensure, pull }

        private func stream(
            for request: ModelProvisioningRequest,
            operation: Operation
        ) -> AsyncStream<ProvisionEvent> {
            AsyncStream { continuation in
                let task = Task<Void, Never> {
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
                    } catch let error as ProviderError {
                        continuation.yield(.failed(error))
                    } catch {
                        logger.warning(
                            "Provisioning failed",
                            metadata: [
                                "operation": .string(operation.rawValue),
                                "error": .string(String(describing: error))
                            ]
                        )
                        continuation.yield(.failed(.operationFailed(String(describing: error))))
                    }
                    continuation.finish()
                }

                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }

        private static func useBackgroundFlag(from metadata: [String: JSONValue]) -> Bool {
            guard let value = metadata["useBackgroundSession"] else { return false }
            switch value {
            case let .bool(flag):
                return flag
            case let .string(string):
                return (string as NSString).boolValue
            default:
                return false
            }
        }

        private static func modelFolder(for modelID: String) -> URL {
            InstallableResource.modelFolder()
        }
    }

    private let snapshot: ProviderSnapshot
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Capabilities.WhisperSttCapability")
    private let service: ModelService
    private let provisioning: WhisperModelProvisioning
    private let transcriber: WhisperTranscriberClient
    private let installables: StorageInstallablesClient

    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var continuationToken: UUID?
    private var hasEmittedConnected = false
    private var pendingEvents: [SttSessionEvent] = []
    private var activeTranscriptionID: UUID?
    private var transcriptionTask: Task<Void, Never>?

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

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        try await performListModels(request)
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try await performStartTranscribe(request)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        try await performEndTranscribe(transcriptionID: transcriptionID)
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

private extension WhisperSttCapability {
    func performListModels(_ request: SttModelListRequest) async throws {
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

    func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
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

    func emit(_ event: SttSessionEvent) {
        if let continuation {
            continuation.yield(event)
            return
        }

        pendingEvents.append(event)
        if pendingEvents.count > eventBufferLimit {
            pendingEvents.removeFirst(pendingEvents.count - eventBufferLimit)
        }
    }

    func handleTermination(for token: UUID) {
        guard token == continuationToken else { return }
        continuation = nil
        continuationToken = nil
        hasEmittedConnected = false
        pendingEvents.removeAll(keepingCapacity: true)
    }

    func performStartTranscribe(_ request: SttTranscriptionRequest) async throws {
        try Task.checkCancellation()
        guard activeTranscriptionID == nil else {
            throw ProviderError.operationFailed("Another transcription is already running.")
        }

        let configuration = try configuration(for: request)
        let resolvedModelID = configuration.modelID ?? configuration.fallbackModelID
        guard let modelURL = await installables.localURL(.stt, .whisper, resolvedModelID) else {
            throw ProviderError.operationFailed("Whisper model is not installed.")
        }
        let modelFolder = modelURL.hasDirectoryPath ? modelURL : modelURL.deletingLastPathComponent()
        activeTranscriptionID = request.transcriptionID
        logger.info(
            "Starting Whisper transcription",
            metadata: [
                "transcriptionId": .string(request.transcriptionID.uuidString),
                "modelID": .string(configuration.modelID ?? configuration.fallbackModelID),
                "language": .string(configuration.languageCode ?? "auto")
            ]
        )

        do {
            guard await AudioProcessor.requestRecordPermission() else {
                throw WhisperTranscriberClient.WhisperTranscriberError.microphonePermissionDenied
            }
            try await transcriber.prepare(
                WhisperTranscriberClient.Configuration(
                    modelID: configuration.modelID,
                    fallbackModelID: configuration.fallbackModelID,
                    languageCode: configuration.languageCode,
                    modelFolder: modelFolder
                )
            )
            let events = try await transcriber.startRecording()
            transcriptionTask = Task<Void, Never> { [weak self] in
                await self?.consumeTranscription(events: events, transcriptionID: request.transcriptionID)
            }
        } catch let error as WhisperTranscriberClient.WhisperTranscriberError {
            activeTranscriptionID = nil
            await transcriber.reset()
            let payload = makeErrorPayload(
                message: whisperTranscriberMessage(for: error),
                transcriptionID: request.transcriptionID,
                extra: ["reason": String(describing: error)]
            )
            emit(.error(payload))
            throw ProviderError.operationFailed(payload.message)
        } catch {
            activeTranscriptionID = nil
            await transcriber.reset()
            logger.error(
                "Failed to start Whisper transcription",
                metadata: [
                    "transcriptionId": .string(request.transcriptionID.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            let payload = makeErrorPayload(
                message: "Failed to start transcription.",
                transcriptionID: request.transcriptionID,
                extra: ["reason": String(describing: error)]
            )
            emit(.error(payload))
            throw error
        }
    }

    func performEndTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        guard let activeTranscriptionID else { return }
        guard activeTranscriptionID == transcriptionID else {
            throw ProviderError.operationFailed("No active transcription with id \(transcriptionID).")
        }

        logger.info(
            "Stopping Whisper transcription",
            metadata: ["transcriptionId": .string(transcriptionID.uuidString)]
        )
        await transcriber.stopRecording()
    }

    func configuration(for request: SttTranscriptionRequest) throws -> WhisperTranscriberClient.Configuration {
        guard let fallback = request.params?.fallbackModelID?.nonEmpty ??
            request.params?.modelID?.nonEmpty
        else {
            throw ProviderError.operationFailed("STT transcription missing model selection.")
        }

        let requested = request.params?.modelID?.nonEmpty
        return WhisperTranscriberClient.Configuration(
            modelID: requested,
            fallbackModelID: fallback,
            languageCode: request.params?.languageCode?.nonEmpty
        )
    }

    func consumeTranscription(
        events: AsyncStream<TranscriptionEvent>,
        transcriptionID: UUID
    ) async {
        for await event in events {
            guard Task.isCancelled == false else { break }
            let shouldContinue = await handleTranscriptionEvent(event, transcriptionID: transcriptionID)
            if shouldContinue == false {
                break
            }
        }
        await finalizeTranscription(id: transcriptionID)
    }

    @discardableResult
    func handleTranscriptionEvent(
        _ event: TranscriptionEvent,
        transcriptionID: UUID
    ) async -> Bool {
        switch event {
        case .partial, .final:
            let payload = SttTranscriptionStreamEvent(
                transcriptionID: transcriptionID,
                event: event
            )
            emit(.transcription(payload))
            return true

        case .finished:
            let payload = SttTranscriptionStreamEvent(
                transcriptionID: transcriptionID,
                event: event
            )
            emit(.transcription(payload))
            return false

        case let .error(message):
            let payload = SttTranscriptionStreamEvent(
                transcriptionID: transcriptionID,
                event: .error(message)
            )
            emit(.transcription(payload))
            await transcriber.reset()
            return false
        }
    }

    func finalizeTranscription(id: UUID) async {
        guard activeTranscriptionID == id else { return }
        logger.info(
            "Whisper transcription finished",
            metadata: ["transcriptionId": .string(id.uuidString)]
        )
        transcriptionTask = nil
        activeTranscriptionID = nil
    }

    func makeErrorPayload(
        message: String,
        transcriptionID: UUID?,
        extra: [String: String] = [:]
    ) -> RealtimeErrorPayload {
        var details: [String: String] = [
            "providerId": snapshot.id.uuidString,
            "providerKind": snapshot.kind.rawValue
        ]
        if let transcriptionID {
            details["transcriptionId"] = transcriptionID.uuidString
        }
        extra.forEach { details[$0.key] = $0.value }
        return RealtimeErrorPayload(message: message, details: details)
    }

    func whisperTranscriberMessage(
        for error: WhisperTranscriberClient.WhisperTranscriberError
    ) -> String {
        switch error {
        case .microphonePermissionDenied:
            return "Microphone access is required for transcription."
        case .recordingAlreadyRunning:
            return "Recording already in progress."
        case .tokenizerUnavailable:
            return "Whisper tokenizer unavailable."
        case .notPrepared, .invalidModelSelection:
            return "STT model is not ready."
        case let .unsupportedSampleRate(rate):
            return "Unsupported audio sample rate: \(rate)."
        }
    }
}

extension WhisperSttCapability.ModelService {
    static var live: Self {
        Self(
            loadSupport: {
                let modelSupport = await WhisperKit.recommendedRemoteModels()
                let supported = Self.filter(models: modelSupport.supported)
                let defaultModel: String
                if supported.contains(modelSupport.default) {
                    defaultModel = modelSupport.default
                } else {
                    defaultModel = supported.last ?? ""
                }
                return STTModelSupport(defaultModel: defaultModel, supportedModels: supported)
            },
            download: { variant, useBackgroundSession, progress in
                let base = InstallableResource.modelFolder()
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
                return location
            }
        )
    }

    private static func filter(models: [String]) -> [String] {
        var filtered = models.filter { model in
            model.contains(".en") == false
                && model.contains("distil") == false
                && (model.contains("-v2") == false)
                && (model.contains("-large") == false || model.contains("_turbo"))
        }

        #if os(iOS)
        filtered = filtered.filter { model in model.contains("large") == false }
        #endif

        return filtered
    }
}
