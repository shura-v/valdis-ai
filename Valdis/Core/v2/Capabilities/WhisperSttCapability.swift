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
        let descriptor: ProviderDescriptor

        init(descriptor: ProviderDescriptor) {
            self.descriptor = descriptor
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            metadata["providerKind"] = .string(descriptor.kind.rawValue)
            metadata["connectionType"] = .string(descriptor.connectionType.rawValue)
            if descriptor.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(descriptor.baseURL)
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
    }

    private let descriptor: ProviderDescriptor
    private let eventBufferLimit: Int
    private let logger = Logger(label: "Capabilities.WhisperSttCapability")
    private let service: ModelService
    private let provisioning: WhisperModelProvisioning

    private var continuation: AsyncStream<SttSessionEvent>.Continuation?
    private var continuationIdentifier: ObjectIdentifier?
    private var hasEmittedConnected = false
    private var pendingEvents: [SttSessionEvent] = []

    init(
        descriptor: ProviderDescriptor,
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: ModelService = .live
    ) {
        self.descriptor = descriptor
        self.eventBufferLimit = eventBufferLimit
        self.service = service
        provisioning = WhisperModelProvisioning(service: service, logger: logger)
    }

    nonisolated var modelProvisioning: ModelProvisioning? { provisioning }

    nonisolated func listModels(_ request: SttModelListRequest) async throws {
        try await performListModels(request)
    }

    nonisolated func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        try await performUnsupported(
            reason: "Streaming transcription is not supported for Whisper providers."
        )
    }

    nonisolated func endTranscribe(transcriptionID: UUID) async throws {
        try await performUnsupported(
            reason: "Streaming transcription is not supported for Whisper providers."
        )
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
                metadata: LogMetadataContext(descriptor: descriptor).metadata([
                    "error": .string(String(describing: error))
                ])
            )
            throw error
        }
    }

    func performUnsupported(reason: String) throws {
        logger.warning(
            "Unsupported STT operation invoked",
            metadata: LogMetadataContext(descriptor: descriptor).metadata([
                "reason": .string(reason)
            ])
        )
        throw ProviderError.capabilityUnavailable(reason)
    }

    func install(continuation: AsyncStream<SttSessionEvent>.Continuation) {
        let identifier = ObjectIdentifier(continuation)
        continuationIdentifier = identifier
        self.continuation = continuation
        continuation.onTermination = { [weak self, identifier] _ in
            Task<Void, Never> { [weak self] in
                await self?.handleTermination(for: identifier)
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

    func handleTermination(for identifier: ObjectIdentifier) {
        guard identifier == continuationIdentifier else { return }
        continuation = nil
        continuationIdentifier = nil
        hasEmittedConnected = false
        pendingEvents.removeAll(keepingCapacity: true)
    }
}

private extension WhisperSttCapability.ModelService {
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
                try await WhisperKit.download(
                    variant: variant,
                    useBackgroundSession: useBackgroundSession
                ) { downloadProgress in
                    let fraction = downloadProgress.fractionCompleted
                    Task<Void, Never> { @MainActor in
                        progress(fraction)
                    }
                }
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
