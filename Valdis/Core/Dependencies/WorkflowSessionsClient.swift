import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct WorkflowSessionsClient: Sendable {
    var resolveLLM: @Sendable (WorkflowLLMSessionRequest) async throws -> WorkflowLLMSession
    var resolveTTS: @Sendable (WorkflowTTSSessionRequest) async throws -> WorkflowTTSSession
    var resolveSTT: @Sendable (WorkflowSTTSessionRequest) async throws -> WorkflowSTTSession
}

struct WorkflowLLMSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
    /// `nil` keeps persisted secrets, an empty string clears the secret, any other value overrides credentials inline.
    var secretOverride: String?
}

struct WorkflowTTSSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
}

struct WorkflowSTTSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
}

struct WorkflowLLMSession: Sendable {
    var listModels: @Sendable () async throws -> [String]
    var probeConnection: @Sendable () async throws -> Void
}

struct WorkflowTTSSession: Sendable {
    var listVoices: @Sendable () async throws -> [TTSVoice]
}

struct WorkflowSTTSession: Sendable {
    var loadModelSupport: @Sendable () async throws -> STTModelSupport
    var download: @Sendable (
        _ modelId: String,
        _ useBackgroundSession: Bool,
        _ onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}

extension WorkflowSessionsClient {
    static func live(
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy
    ) -> Self {
        let resolver = WorkflowSessionResolver(
            llmFactory: llmFactory,
            sttFactory: sttFactory,
            ttsFactory: ttsFactory,
            policy: policy
        )

        return Self(
            resolveLLM: { request in
                try await resolver.resolveLLM(request)
            },
            resolveTTS: { request in
                try await resolver.resolveTTS(request)
            },
            resolveSTT: { request in
                try await resolver.resolveSTT(request)
            }
        )
    }
}

extension WorkflowSessionsClient {
    static let unimplemented = Self(
        resolveLLM: { _ in
            XCTFail("WorkflowSessionsClient.resolveLLM is unimplemented")
            return WorkflowLLMSession(
                listModels: { throw WorkflowSessionsUnimplementedError() },
                probeConnection: { throw WorkflowSessionsUnimplementedError() }
            )
        },
        resolveTTS: { _ in
            XCTFail("WorkflowSessionsClient.resolveTTS is unimplemented")
            return WorkflowTTSSession(
                listVoices: { throw WorkflowSessionsUnimplementedError() }
            )
        },
        resolveSTT: { _ in
            XCTFail("WorkflowSessionsClient.resolveSTT is unimplemented")
            return WorkflowSTTSession(
                loadModelSupport: { throw WorkflowSessionsUnimplementedError() },
                download: { _, _, _ in throw WorkflowSessionsUnimplementedError() }
            )
        }
    )
}

private struct WorkflowSessionsUnimplementedError: Error, Sendable {}

private actor WorkflowSessionResolver {
    private let llmFactory: LlmCapabilityFactory
    private let sttFactory: SttCapabilityFactory
    private let ttsFactory: TtsCapabilityFactory
    private let policy: SessionPolicy

    init(
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy
    ) {
        self.llmFactory = llmFactory
        self.sttFactory = sttFactory
        self.ttsFactory = ttsFactory
        self.policy = policy
    }

    func resolveLLM(_ request: WorkflowLLMSessionRequest) async throws -> WorkflowLLMSession {
        let descriptor = normalizedLLMDescriptor(
            request.descriptor,
            secretOverride: request.secretOverride
        )

        return WorkflowLLMSession(
            listModels: { [self, descriptor] in
                try await self.listModels(descriptor: descriptor)
            },
            probeConnection: { [self, descriptor] in
                try await self.probeConnection(descriptor: descriptor)
            }
        )
    }

    func resolveTTS(_ request: WorkflowTTSSessionRequest) async throws -> WorkflowTTSSession {
        let descriptor = request.descriptor

        return WorkflowTTSSession(
            listVoices: { [self, descriptor] in
                try await self.listVoices(descriptor: descriptor)
            }
        )
    }

    func resolveSTT(_ request: WorkflowSTTSessionRequest) async throws -> WorkflowSTTSession {
        let descriptor = request.descriptor

        return WorkflowSTTSession(
            loadModelSupport: { [self, descriptor] in
                try await self.loadModelSupport(descriptor: descriptor)
            },
            download: { [self, descriptor] modelId, useBackgroundSession, onProgress in
                try await self.downloadModel(
                    descriptor: descriptor,
                    modelId: modelId,
                    useBackgroundSession: useBackgroundSession,
                    onProgress: onProgress
                )
            }
        )
    }
}

private extension WorkflowSessionResolver {
    func normalizedLLMDescriptor(
        _ descriptor: ProviderDescriptor,
        secretOverride: String?
    ) -> ProviderDescriptor {
        var resolved = descriptor

        if let secretOverride {
            if secretOverride.isEmpty {
                resolved.keychainRef = ""
                resolved.credentials = nil
                resolved.authKind = .none
            } else {
                resolved.keychainRef = ""
                resolved.credentials = secretOverride
                resolved.authKind = .bearer
            }
            return resolved
        }

        if descriptor.keychainRef.isEmpty == false {
            var keychainDescriptor = descriptor
            keychainDescriptor.credentials = nil
            return keychainDescriptor
        }

        var fallback = descriptor
        fallback.keychainRef = ""
        if let credentials = fallback.credentials, credentials.isEmpty == false {
            fallback.authKind = .bearer
        } else {
            fallback.credentials = nil
            fallback.authKind = .none
        }
        return fallback
    }

    func listModels(descriptor: ProviderDescriptor) async throws -> [String] {
        try await withLlmSession(descriptor: descriptor) { session in
            let requestID = UUID()
            let stream = await session.events()
            let waiter = Task<[String], Error> {
                try await self.waitForModelList(
                    stream: stream,
                    requestID: requestID
                )
            }

            do {
                try await session.listModels(LlmModelListRequest(requestID: requestID))
                let models = try await waiter.value
                return models
            } catch {
                waiter.cancel()
                throw error
            }
        }
    }

    func probeConnection(descriptor: ProviderDescriptor) async throws {
        _ = try await listModels(descriptor: descriptor)
    }

    func listVoices(descriptor: ProviderDescriptor) async throws -> [TTSVoice] {
        try await withTtsSession(descriptor: descriptor) { session in
            let requestID = UUID()
            let stream = await session.events()
            let waiter = Task<[TTSVoice], Error> {
                try await self.waitForVoiceList(
                    stream: stream,
                    requestID: requestID
                )
            }

            do {
                try await session.listModels(TtsModelListRequest(requestID: requestID))
                let voices = try await waiter.value
                return voices
            } catch {
                waiter.cancel()
                throw error
            }
        }
    }

    func loadModelSupport(descriptor: ProviderDescriptor) async throws -> STTModelSupport {
        try await withSttSession(descriptor: descriptor) { session in
            let requestID = UUID()
            let stream = await session.events()
            let waiter = Task<STTModelSupport, Error> {
                try await self.waitForModelSupport(
                    stream: stream,
                    requestID: requestID
                )
            }

            do {
                try await session.listModels(SttModelListRequest(requestID: requestID))
                let support = try await waiter.value
                return support
            } catch {
                waiter.cancel()
                throw error
            }
        }
    }

    func downloadModel(
        descriptor: ProviderDescriptor,
        modelId: String,
        useBackgroundSession: Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()

        let capability = try await sttFactory.make(descriptor)
        guard let provisioning = capability.modelProvisioning else {
            throw ProviderError.capabilityUnavailable("STT capability does not support provisioning")
        }

        var metadata: [String: JSONValue] = [:]
        metadata["useBackgroundSession"] = .bool(useBackgroundSession)
        let request = ModelProvisioningRequest(
            modelID: modelId,
            metadata: metadata
        )

        let router = ModelProvisioningRouter(capability: provisioning)
        let stream = try router.route(
            request,
            storageKind: descriptor.storageKind,
            connectionType: descriptor.connectionType
        )

        return try await consumeProvisioningStream(
            stream,
            onProgress: onProgress
        )
    }

    func withLlmSession<R>(
        descriptor: ProviderDescriptor,
        _ body: @escaping @Sendable (LlmSession) async throws -> R
    ) async throws -> R {
        let capability = try await llmFactory.make(descriptor)
        let session = LlmSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy
        )

        defer {
            Task<Void, Never> {
                await session.teardown()
            }
        }

        return try await body(session)
    }

    func withSttSession<R>(
        descriptor: ProviderDescriptor,
        _ body: @escaping @Sendable (SttSession) async throws -> R
    ) async throws -> R {
        let capability = try await sttFactory.make(descriptor)
        let session = SttSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy
        )

        defer {
            Task<Void, Never> {
                await session.teardown()
            }
        }

        return try await body(session)
    }

    func withTtsSession<R>(
        descriptor: ProviderDescriptor,
        _ body: @escaping @Sendable (TtsSession) async throws -> R
    ) async throws -> R {
        let capability = try await ttsFactory.make(descriptor)
        let session = TtsSession(
            descriptor: descriptor,
            capability: capability,
            policy: policy
        )

        defer {
            Task<Void, Never> {
                await session.teardown()
            }
        }

        return try await body(session)
    }

    func waitForModelList(
        stream: AsyncStream<LlmSessionEvent>,
        requestID: UUID
    ) async throws -> [String] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case let .providerModelListResponse(response):
                guard response.requestID == requestID.uuidString else { continue }
                return response.models.map(\.id)
            case let .error(error):
                throw ProviderError.operationFailed(error.message)
            case let .disconnected(disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "Provider disconnected"
                throw ProviderError.operationFailed(reason)
            default:
                continue
            }
        }
        throw ProviderError.operationFailed("Model list response missing")
    }

    func waitForVoiceList(
        stream: AsyncStream<TtsSessionEvent>,
        requestID: UUID
    ) async throws -> [TTSVoice] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case let .voiceListResponse(response):
                guard response.requestID == requestID else { continue }
                return response.voices
            case let .error(error):
                throw ProviderError.operationFailed(error.message)
            case let .disconnected(disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "TTS capability disconnected"
                throw ProviderError.operationFailed(reason)
            default:
                continue
            }
        }
        throw ProviderError.operationFailed("Voice list response missing")
    }

    func waitForModelSupport(
        stream: AsyncStream<SttSessionEvent>,
        requestID: UUID
    ) async throws -> STTModelSupport {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case let .modelSupportResponse(response):
                guard response.requestID == requestID else { continue }
                return response.support
            case let .error(error):
                throw ProviderError.operationFailed(error.message)
            case let .disconnected(disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "STT capability disconnected"
                throw ProviderError.operationFailed(reason)
            case .connected:
                continue
            }
        }
        throw ProviderError.operationFailed("STT model support response missing")
    }

    func consumeProvisioningStream(
        _ stream: AsyncStream<ProvisionEvent>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .started:
                continue
            case let .progress(progress):
                if let fraction = progress.fractionCompleted {
                    onProgress(fraction)
                }
            case let .completed(model):
                guard let location = model.location else {
                    throw ProviderError.operationFailed("Provisioning completed without location")
                }
                return location
            case let .failed(error):
                throw error
            case .cancelled:
                throw CancellationError()
            }
        }
        throw ProviderError.operationFailed("Provisioning finished without completion")
    }
}

private enum WorkflowSessionsClientKey: DependencyKey {
    static let liveValue = WorkflowSessionsClient.unimplemented
}

extension DependencyValues {
    var workflowSessions: WorkflowSessionsClient {
        get { self[WorkflowSessionsClientKey.self] }
        set { self[WorkflowSessionsClientKey.self] = newValue }
    }
}
