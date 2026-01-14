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
                                "error": .string(String(describing: error)),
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
            case .bool(let flag):
                return flag
            case .string(let string):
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
    nonisolated var supportedLanguages: [String]? { Self.supportedLanguageCodes }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        try await performListModels(request)
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try await performStartTranscribe(request)
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        try await performEndTranscribe(transcriptionID: transcriptionID)
    }

    nonisolated func pauseTranscribe(transcriptionID: UUID) async throws {
        try await performPauseTranscribe(transcriptionID: transcriptionID)
    }

    nonisolated func resumeTranscribe(transcriptionID: UUID) async throws {
        try await performResumeTranscribe(transcriptionID: transcriptionID)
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

    fileprivate func performStartTranscribe(_ request: SttTranscriptionRequest) async throws {
        try Task.checkCancellation()
        guard activeTranscriptionID == nil else {
            throw CapabilityError(code: .recordingAlreadyRunning)
        }

        let configuration = try configuration(for: request)
        let modelID = configuration.modelID
        guard let modelURL = await installables.localURL(.stt, .whisper, modelID) else {
            throw CapabilityError(code: .modelNotInstalled)
        }
        let modelFolder = resolveModelFolder(modelURL, modelID: modelID)
        activeTranscriptionID = request.transcriptionID
        logger.info(
            "Starting Whisper transcription",
            metadata: [
                "transcriptionId": .string(request.transcriptionID.uuidString),
                "modelID": .string(modelID),
                "language": .string(configuration.languageCode ?? "auto"),
            ]
        )

        do {
            guard await AudioProcessor.requestRecordPermission() else {
                throw CapabilityError(code: .microphonePermissionDenied)
            }
            let events = try await transcriber.startRecording(
                WhisperTranscriberClient.Configuration(
                    modelID: modelID,
                    languageCode: configuration.languageCode,
                    modelFolder: modelFolder
                )
            )
            transcriptionTask = Task<Void, Never> { [weak self] in
                await self?.consumeTranscription(events: events, transcriptionID: request.transcriptionID)
            }
        } catch let error as CapabilityError {
            activeTranscriptionID = nil
            transcriptionTask = nil
            await transcriber.stopRecording()
            let payload = makeErrorPayload(
                message: error.message,
                transcriptionID: request.transcriptionID,
                extra: [
                    "reason": String(describing: error),
                    "code": error.code.rawValue,
                ]
            )
            emit(.error(payload))
            throw error
        } catch let whisperError as WhisperError {
            activeTranscriptionID = nil
            transcriptionTask = nil
            await transcriber.stopRecording()
            let capabilityError = mapWhisperError(whisperError)
            let payload = makeErrorPayload(
                message: capabilityError.message,
                transcriptionID: request.transcriptionID,
                extra: [
                    "reason": String(describing: whisperError),
                    "code": capabilityError.code.rawValue,
                ]
            )
            emit(.error(payload))
            throw capabilityError
        } catch {
            activeTranscriptionID = nil
            transcriptionTask = nil
            await transcriber.stopRecording()
            logger.error(
                "Failed to start Whisper transcription",
                metadata: [
                    "transcriptionId": .string(request.transcriptionID.uuidString),
                    "error": .string(String(describing: error)),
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

    fileprivate func performEndTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        guard let currentTranscriptionID = activeTranscriptionID else { return }
        guard currentTranscriptionID == transcriptionID else {
            throw CapabilityError(
                code: .transcriptionNotFound,
                message: "No active transcription with id \(transcriptionID)."
            )
        }

        logger.info(
            "Stopping Whisper transcription",
            metadata: ["transcriptionId": .string(transcriptionID.uuidString)]
        )
        transcriptionTask?.cancel()
        transcriptionTask = nil
        activeTranscriptionID = nil
        await transcriber.stopRecording()
    }

    fileprivate func performPauseTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        guard let activeTranscriptionID, activeTranscriptionID == transcriptionID else {
            throw CapabilityError(
                code: .transcriptionNotFound,
                message: "No active transcription with id \(transcriptionID)."
            )
        }
        logger.info(
            "Pausing Whisper transcription",
            metadata: ["transcriptionId": .string(transcriptionID.uuidString)]
        )
        await transcriber.pauseRecording()
    }

    fileprivate func performResumeTranscribe(transcriptionID: UUID) async throws {
        try Task.checkCancellation()
        guard let activeTranscriptionID, activeTranscriptionID == transcriptionID else {
            throw CapabilityError(
                code: .transcriptionNotFound,
                message: "No active transcription with id \(transcriptionID)."
            )
        }
        logger.info(
            "Resuming Whisper transcription",
            metadata: ["transcriptionId": .string(transcriptionID.uuidString)]
        )
        try await transcriber.resumeRecording()
    }

    fileprivate struct StartConfiguration: Equatable, Sendable {
        var modelID: String
        var languageCode: String?
    }

    fileprivate func configuration(for request: SttTranscriptionRequest) throws -> StartConfiguration {
        return StartConfiguration(
            modelID: request.modelID,
            languageCode: request.languageCode.nonEmpty
        )
    }

    fileprivate func resolveModelFolder(_ url: URL, modelID: String) -> URL {
        let fileManager = FileManager.default
        if url.lastPathComponent == modelID {
            return ensureDirectory(url)
        }

        let candidate = url.appendingPathComponent(modelID, isDirectory: true)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return candidate
        }

        return ensureDirectory(url)
    }

    private func ensureDirectory(_ url: URL) -> URL {
        if url.hasDirectoryPath {
            return url
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return url
        }
        return url.deletingLastPathComponent()
    }

    fileprivate func consumeTranscription(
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
    fileprivate func handleTranscriptionEvent(
        _ event: TranscriptionEvent,
        transcriptionID: UUID
    ) async -> Bool {
        switch event {
        case .transcriptedSegments(let snapshot):
            let text = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.shouldIgnoreWhisperTranscript(text) == false else {
                return true
            }
            let payload = SttTranscriptionStreamEvent(
                transcriptionID: transcriptionID,
                event: event
            )
            emit(.transcription(payload))
            return true
        case .error(let error):
            let payload = SttTranscriptionStreamEvent(
                transcriptionID: transcriptionID,
                event: .error(error)
            )
            emit(.transcription(payload))
            await transcriber.stopRecording()
            return false
        default:
            let payload = SttTranscriptionStreamEvent(
                transcriptionID: transcriptionID,
                event: event
            )
            emit(.transcription(payload))
            return true
        }
    }

    fileprivate func finalizeTranscription(id: UUID) async {
        guard activeTranscriptionID == id else { return }
        logger.info(
            "Whisper transcription finished",
            metadata: ["transcriptionId": .string(id.uuidString)]
        )
        transcriptionTask = nil
        activeTranscriptionID = nil
    }

    fileprivate func mapWhisperError(_ error: WhisperError) -> CapabilityError {
        switch error {
        case let .tokenizerUnavailable(message):
            return CapabilityError(
                code: .tokenizerUnavailable,
                details: ["reason": message]
            )
        case let .modelsUnavailable(message):
            return CapabilityError(
                code: .modelNotInstalled,
                details: ["reason": message]
            )
        case let .microphoneUnavailable(message):
            return CapabilityError(
                code: .microphoneUnavailable,
                message: message,
                details: ["reason": message]
            )
        case let .initializationError(message):
            return CapabilityError(
                code: .modelNotInstalled,
                details: ["reason": message]
            )
        case let .prefillFailed(message),
             let .audioProcessingFailed(message),
             let .decodingLogitsFailed(message),
             let .segmentingFailed(message),
             let .loadAudioFailed(message),
             let .prepareDecoderInputsFailed(message),
             let .transcriptionFailed(message),
             let .decodingFailed(message):
            return CapabilityError(
                code: .internalTranscriptionError,
                message: message,
                details: ["reason": message]
            )
        }
    }

    fileprivate func makeErrorPayload(
        message: String,
        transcriptionID: UUID?,
        extra: [String: String] = [:]
    ) -> RealtimeErrorPayload {
        var details: [String: String] = [
            "providerId": snapshot.id.uuidString,
            "providerKind": snapshot.kind.rawValue,
        ]
        if let transcriptionID {
            details["transcriptionId"] = transcriptionID.uuidString
        }
        extra.forEach { details[$0.key] = $0.value }
        return RealtimeErrorPayload(message: message, details: details)
    }

}

private extension WhisperSttCapability {
    static func shouldIgnoreWhisperTranscript(_ text: String) -> Bool {
        if isIgnoredPhrase(text) {
            return true
        }
        if isBracketedServiceNote(text) {
            return true
        }
        guard let body = removingTrailingEllipsis(from: text) else {
            return false
        }
        return isSingleSentence(body)
    }

    static func isIgnoredPhrase(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return false }
        return ignoredPhrases.contains(trimmed.lowercased())
    }

    static func isBracketedServiceNote(_ text: String) -> Bool {
        guard let first = text.first, let last = text.last else { return false }
        return first == "[" && last == "]"
    }

    static func removingTrailingEllipsis(from text: String) -> String? {
        if text.hasSuffix("\u{2026}") {
            return String(text.dropLast())
        }
        if text.hasSuffix("...") {
            return String(text.dropLast(3))
        }
        return nil
    }

    static func isSingleSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return true }
        return containsNonEllipsisSentenceTerminator(trimmed) == false
    }

    static func containsNonEllipsisSentenceTerminator(_ text: String) -> Bool {
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "!" || character == "?" {
                return true
            }
            if character == "." {
                var dotCount = 1
                var nextIndex = index + 1
                while nextIndex < characters.count, characters[nextIndex] == "." {
                    dotCount += 1
                    nextIndex += 1
                }
                if dotCount == 1 {
                    return true
                }
                index = nextIndex
                continue
            }
            if character == "\u{2026}" {
                index += 1
                continue
            }
            index += 1
        }
        return false
    }

    private static let ignoredPhrases: Set<String> = [
        "субтитры сделал dimatorzok"
    ]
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
        let filtered = models.filter { model in
            model.contains(".en") == false
                && (model.contains("-v2") == false)
                && (model.contains("-large") == false || model.contains("_turbo"))
        }

        return filtered
    }
}
