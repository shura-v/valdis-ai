import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct SessionsClient: Sendable {
    var resolveLLM: @Sendable (LLMSessionRequest) async throws -> LLMSession
    var resolveTTS: @Sendable (TTSSessionRequest) async throws -> TTSSession
    var resolveSTT: @Sendable (STTSessionRequest) async throws -> STTSession
}

struct LLMSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
    /// `nil` keeps persisted secrets, an empty string clears the secret, any other value overrides credentials inline.
    var secretOverride: String?
}

struct TTSSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
}

struct STTSessionRequest: Equatable, Sendable {
    var descriptor: ProviderDescriptor
}

struct LLMSession: Sendable {
    var listModels: @Sendable () async throws -> [String]
    var probeConnection: @Sendable () async throws -> Void
}

struct TTSSession: Sendable {
    var listVoices: @Sendable () async throws -> [TTSVoice]
}

struct STTSession: Sendable {
    var loadModelSupport: @Sendable () async throws -> STTModelSupport
    var download:
        @Sendable (
            _ modelId: String,
            _ useBackgroundSession: Bool,
            _ onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> URL
}

extension SessionsClient {
    static func live(
        llmFactory: LlmCapabilityFactory,
        sttFactory: SttCapabilityFactory,
        ttsFactory: TtsCapabilityFactory,
        policy: SessionPolicy
    ) -> Self {
        let resolver = SessionResolver(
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

extension SessionsClient {
    static let unimplemented = Self(
        resolveLLM: { _ in
            XCTFail("SessionsClient.resolveLLM is unimplemented")
            return LLMSession(
                listModels: { throw SessionsUnimplementedError() },
                probeConnection: { throw SessionsUnimplementedError() }
            )
        },
        resolveTTS: { _ in
            XCTFail("SessionsClient.resolveTTS is unimplemented")
            return TTSSession(
                listVoices: { throw SessionsUnimplementedError() }
            )
        },
        resolveSTT: { _ in
            XCTFail("SessionsClient.resolveSTT is unimplemented")
            return STTSession(
                loadModelSupport: { throw SessionsUnimplementedError() },
                download: { _, _, _ in throw SessionsUnimplementedError() }
            )
        }
    )
}

private struct SessionsUnimplementedError: Error, Sendable {}

private actor SessionResolver {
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

    func resolveLLM(_ request: LLMSessionRequest) async throws -> LLMSession {
        let descriptor = normalizedLLMDescriptor(
            request.descriptor,
            secretOverride: request.secretOverride
        )

        return LLMSession(
            listModels: { [self, descriptor] in
                try await self.listModels(descriptor: descriptor)
            },
            probeConnection: { [self, descriptor] in
                try await self.probeConnection(descriptor: descriptor)
            }
        )
    }

    func resolveTTS(_ request: TTSSessionRequest) async throws -> TTSSession {
        let descriptor = request.descriptor

        return TTSSession(
            listVoices: { [self, descriptor] in
                try await self.listVoices(descriptor: descriptor)
            }
        )
    }

    func resolveSTT(_ request: STTSessionRequest) async throws -> STTSession {
        let descriptor = request.descriptor

        return STTSession(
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

extension SessionResolver {
    fileprivate func normalizedLLMDescriptor(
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

    fileprivate func listModels(descriptor: ProviderDescriptor) async throws -> [String] {
        return try await withLlmSession(descriptor: descriptor) { session in
            try await session.listModels(LlmModelListRequest(requestID: UUID()))
        }
    }

    fileprivate func probeConnection(descriptor: ProviderDescriptor) async throws {
        _ = try await listModels(descriptor: descriptor)
    }

    fileprivate func listVoices(descriptor: ProviderDescriptor) async throws -> [TTSVoice] {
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

    fileprivate func loadModelSupport(descriptor: ProviderDescriptor) async throws -> STTModelSupport {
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

    fileprivate func downloadModel(
        descriptor: ProviderDescriptor,
        modelId: String,
        useBackgroundSession: Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()

        let snapshot = makeSnapshot(from: descriptor, capability: .stt)
        let capability = try await sttFactory.make(snapshot)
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

    fileprivate func withLlmSession<R>(
        descriptor: ProviderDescriptor,
        _ body: @escaping @Sendable (LlmSession) async throws -> R
    ) async throws -> R {
        let snapshot = makeSnapshot(from: descriptor, capability: .llm)
        let capability = try await llmFactory.make(snapshot)
        let session = LlmSession(
            snapshot: snapshot,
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

    fileprivate func withSttSession<R>(
        descriptor: ProviderDescriptor,
        _ body: @escaping @Sendable (SttSession) async throws -> R
    ) async throws -> R {
        let snapshot = makeSnapshot(from: descriptor, capability: .stt)
        let capability = try await sttFactory.make(snapshot)
        let session = SttSession(
            snapshot: snapshot,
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

    fileprivate func withTtsSession<R>(
        descriptor: ProviderDescriptor,
        _ body: @escaping @Sendable (TtsSession) async throws -> R
    ) async throws -> R {
        let snapshot = makeSnapshot(from: descriptor, capability: .tts)
        let capability = try await ttsFactory.make(snapshot)
        let session = TtsSession(
            snapshot: snapshot,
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

    fileprivate func waitForModelList(
        stream: AsyncStream<LlmSessionEvent>,
        requestID: UUID
    ) async throws -> [String] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .providerTagsResponse(let response):
                guard response.requestID == requestID.uuidString else { continue }
                return response.models.map(\.id)
            case .error(let error):
                throw ProviderError.operationFailed(error.message)
            case .disconnected(let disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "Provider disconnected"
                throw ProviderError.operationFailed(reason)
            default:
                continue
            }
        }
        throw ProviderError.operationFailed("Model list response missing")
    }

    fileprivate func withTimeout<T: Sendable>(
        duration: Duration,
        message: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard duration > .zero else {
            return try await operation()
        }

        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }

            group.addTask {
                try await Task.sleep(for: duration)
                throw ProviderError.operationFailed(message)
            }

            guard let result = try await group.next() else {
                throw ProviderError.operationFailed(message)
            }

            group.cancelAll()
            return result
        }
    }

    fileprivate func waitForVoiceList(
        stream: AsyncStream<TtsSessionEvent>,
        requestID: UUID
    ) async throws -> [TTSVoice] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .voiceListResponse(let response):
                guard response.requestID == requestID else { continue }
                return response.voices
            case .error(let error):
                throw ProviderError.operationFailed(error.message)
            case .disconnected(let disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "TTS capability disconnected"
                throw ProviderError.operationFailed(reason)
            default:
                continue
            }
        }
        throw ProviderError.operationFailed("Voice list response missing")
    }

    fileprivate func waitForModelSupport(
        stream: AsyncStream<SttSessionEvent>,
        requestID: UUID
    ) async throws -> STTModelSupport {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .modelSupportResponse(let response):
                guard response.requestID == requestID else { continue }
                return response.support
            case .error(let error):
                throw ProviderError.operationFailed(error.message)
            case .disconnected(let disconnection):
                if disconnection.willRetry { continue }
                let reason = disconnection.reason ?? "STT capability disconnected"
                throw ProviderError.operationFailed(reason)
            case .connected:
                continue
            }
        }
        throw ProviderError.operationFailed("STT model support response missing")
    }

    fileprivate func consumeProvisioningStream(
        _ stream: AsyncStream<ProvisionEvent>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .started:
                continue
            case .progress(let progress):
                if let fraction = progress.fractionCompleted {
                    onProgress(fraction)
                }
            case .completed(let model):
                guard let location = model.location else {
                    throw ProviderError.operationFailed("Provisioning completed without location")
                }
                return location
            case .failed(let error):
                throw error
            case .cancelled:
                throw CancellationError()
            }
        }
        throw ProviderError.operationFailed("Provisioning finished without completion")
    }

    fileprivate func makeSnapshot(
        from descriptor: ProviderDescriptor,
        capability: Capability
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            id: descriptor.id,
            capability: capability,
            kind: descriptor.kind,
            label: descriptor.kind.label,
            baseURL: descriptor.baseURL,
            authKind: descriptor.authKind,
            keychainRef: descriptor.keychainRef,
            credentials: descriptor.credentials,
            updatedAt: .now
        )
    }
}

private enum SessionsClientKey: DependencyKey {
    static let liveValue = SessionsClient.unimplemented
}

extension DependencyValues {
    var sessions: SessionsClient {
        get { self[SessionsClientKey.self] }
        set { self[SessionsClientKey.self] = newValue }
    }
}
