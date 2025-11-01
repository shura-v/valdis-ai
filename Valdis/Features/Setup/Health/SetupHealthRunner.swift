//
//  SetupHealthRunner.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import ComposableArchitecture
import Foundation
import Logging

fileprivate typealias ProvisioningHandler = @Sendable (ModelProvisioningRequest) async throws -> Void

@MainActor
final class SetupHealthRunner {
    private struct RunnerError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    private let selection: SelectionContext
    private let settingsStore: StoreOf<AppSettingsFeature>
    private let sessions: SessionsClient?
    private let storage: StorageClient
    private let capabilitySessions: CapabilitySessionRegistryClient?
    private let sessionPolicy: SessionPolicy
    private let logger = Logger(label: "SetupHealthRunner")

    init(
        settingsStore: StoreOf<AppSettingsFeature>,
        selection: SelectionContext,
        sessions: SessionsClient? = nil,
        storage: StorageClient,
        capabilitySessions: CapabilitySessionRegistryClient? = nil,
        sessionPolicy: SessionPolicy = SessionPolicy()
    ) {
        self.selection = selection
        self.settingsStore = settingsStore
        self.sessions = sessions
        self.storage = storage
        self.capabilitySessions = capabilitySessions
        self.sessionPolicy = sessionPolicy
    }

    func run(request: SetupHealthRequest) -> AsyncStream<SetupHealthEvent> {
        AsyncStream { continuation in
            let task = Task<Void, Never> { @MainActor [weak self] in
                guard let self else { return }
                await self.execute(request: request, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

extension SetupHealthRunner {
    internal func checkProvider() async -> Result<Void, Error> {
        guard let provider = selection.llmProvider else {
            return .failure(RunnerError(message: "No LLM provider selected"))
        }

        let isLocalServerEnabled = settingsStore.withState(\.isLocalRealtimeServerEnabled)
        if isLocalServerEnabled, provider.kind == .serverBacked {
            return .failure(
                RunnerError(message: CapabilitySetupFeature.State.serverBackedConflictMessage)
            )
        }

        if let capabilitySessions {
            guard let session = await capabilitySessions.existingLLMSession() else {
                return .failure(RunnerError(message: "LLM session is not active"))
            }

            do {
                _ = try await fetchLlmModels(using: session)
                return .success(())
            } catch {
                return .failure(error)
            }
        }

        guard let sessions else {
            return .failure(RunnerError(message: "LLM session is not active"))
        }

        let descriptor = ProviderDescriptor(snapshot: provider)

        do {
            let session = try await sessions.resolveLLM(
                LLMSessionRequest(descriptor: descriptor, secretOverride: nil)
            )
            try await session.probeConnection()
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}

private extension SetupHealthRunner {
    func execute(
        request: SetupHealthRequest,
        continuation: AsyncStream<SetupHealthEvent>.Continuation
    ) async {
        let items = makeItems()
        continuation.yield(.bootstrap(items))

        guard items.isEmpty == false else {
            continuation.yield(.finished(allPassed: true))
            continuation.finish()
            return
        }

        let clock = ContinuousClock()
        var allPassed = true

        for item in items {
            if Task.isCancelled {
                continuation.finish()
                return
            }

            continuation.yield(.statusChanged(id: item.id, status: .checking))

            let startedAt = clock.now
            let result = await runCheck(for: item.kind)

            if Task.isCancelled {
                continuation.finish()
                return
            }

            switch result {
            case .success:
                break
            case .failure(let error):
                allPassed = false
                logger.error("\(error.localizedDescription)")
            }

            let elapsed = startedAt.duration(to: clock.now)
            if elapsed < request.minStepDuration {
                do {
                    try await Task.sleep(for: request.minStepDuration - elapsed)
                } catch {
                    continuation.finish()
                    return
                }
            }

            if Task.isCancelled {
                continuation.finish()
                return
            }

            let status: SetupHealthStatus
            switch result {
            case .success:
                status = .ok
            case .failure(let error):
                status = .error(error.localizedDescription)
            }

            continuation.yield(.statusChanged(id: item.id, status: status))
            continuation.yield(.revealNext(id: item.id))
        }

        continuation.yield(.finished(allPassed: allPassed))
        continuation.finish()
    }

    func makeItems() -> [SetupHealthItemDescriptor] {
        var items: [SetupHealthItemDescriptor] = []

        let isLocalServerEnabled = settingsStore.isLocalRealtimeServerEnabled
        let hasServerBackedConflict = isLocalServerEnabled
            && selection.llmProvider?.kind == .serverBacked

        if isLocalServerEnabled {
            items.append(
                SetupHealthItemDescriptor(
                    kind: .server,
                    title: "Server",
                    symbolSystemName: "macmini.fill"
                )
            )
        }

        items.append(
            SetupHealthItemDescriptor(
                kind: .provider,
                title: "Provider",
                symbolSystemName: "compass.drawing"
            )
        )

        if hasServerBackedConflict == false {
            items.append(
                SetupHealthItemDescriptor(
                    kind: .model,
                    title: "Model",
                    symbolSystemName: "brain.fill"
                )
            )
        }

        items.append(contentsOf: [
            SetupHealthItemDescriptor(
                kind: .stt,
                title: "Speech recognition",
                symbolSystemName: "mic.fill"
            ),
            SetupHealthItemDescriptor(
                kind: .tts,
                title: "Text to speech",
                symbolSystemName: "mouth.fill"
            ),
        ])

        return items
    }

    func runCheck(for kind: SetupHealthCheckKind) async -> Result<Void, Error> {
        switch kind {
        case .server:
            return await checkServer()
        case .provider:
            return await checkProvider()
        case .model:
            return await checkModel()
        case .stt:
            return await checkSTT()
        case .tts:
            return await checkTTS()
        }
    }

    func checkServer() async -> Result<Void, Error> {
        if settingsStore.isLocalRealtimeServerEnabled {
            let port = settingsStore.realtimeLocalServerPort
            guard (1...65_535).contains(port) else {
                return .failure(RunnerError(message: "Invalid local port"))
            }
        }
        return .success(())
    }

    func checkModel() async -> Result<Void, Error> {
        guard let llmSelection = selection.llm else {
            return .failure(RunnerError(message: "No LLM model selected"))
        }
        guard let provider = selection.llmProvider else {
            return .failure(RunnerError(message: "No LLM provider selected"))
        }

        let modelID = llmSelection.resourceID
        guard modelID.isEmpty == false else {
            return .failure(RunnerError(message: "No LLM model selected"))
        }

        if let capabilitySessions {
            guard let session = await capabilitySessions.existingLLMSession() else {
                return .failure(RunnerError(message: "LLM session is not active"))
            }

            do {
                let models = try await fetchLlmModels(using: session)
                guard models.contains(modelID) else {
                    return .failure(RunnerError(message: "Selected LLM model is not available"))
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }

        guard let sessions else {
            return .failure(RunnerError(message: "LLM session is not active"))
        }

        let descriptor = ProviderDescriptor(snapshot: provider)

        do {
            let session = try await sessions.resolveLLM(
                LLMSessionRequest(descriptor: descriptor, secretOverride: nil)
            )
            let models = try await session.listModels()
            guard models.contains(modelID) else {
                return .failure(RunnerError(message: "Selected LLM model is not available"))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func checkSTT() async -> Result<Void, Error> {
        guard let sttSelection = selection.stt, let provider = selection.sttProvider else {
            return .failure(RunnerError(message: "No STT configuration selected"))
        }

        let modelID = sttSelection.resourceID
        guard modelID.isEmpty == false else {
            return .failure(RunnerError(message: "No STT model selected"))
        }

        let descriptor = ProviderDescriptor(snapshot: provider)
        let storageKind = provider.storageKind
        let connectionType = provider.connectionType
        let providerKind = provider.kind
        let storageClient = storage

        if let capabilitySessions {
            guard let session = await capabilitySessions.existingSTTSession() else {
                return .failure(RunnerError(message: "STT session is not active"))
            }

            do {
                let support = try await fetchSttModelSupport(using: session)
                if support.supportedModels.isEmpty == false,
                   support.supportedModels.contains(modelID) == false {
                    return .failure(RunnerError(message: "Selected STT model is not supported"))
                }

                let validateLocalModel: ProvisioningHandler = { request in
                    if support.supportedModels.isEmpty == false,
                       support.supportedModels.contains(request.modelID) == false {
                        throw RunnerError(message: "Selected STT model is not supported")
                    }

                    if storageKind == .appSupport {
                        let url = await storageClient.installables.localURL(.stt, providerKind, request.modelID)
                        guard let url else {
                            throw RunnerError(message: "STT model is missing")
                        }
                        let size = await healthCheckFileSize(at: url)
                        guard size > 0 else {
                            throw RunnerError(message: "STT model is empty")
                        }
                    }
                }

                let ensureHandler: ProvisioningHandler?
                if storageKind == .system {
                    ensureHandler = { _ in }
                } else {
                    ensureHandler = nil
                }

                let provisioning = HealthCheckProvisioning(
                    download: storageKind == .system ? nil : validateLocalModel,
                    ensure: ensureHandler,
                    pull: storageKind == .providerLocal ? validateLocalModel : nil
                )

                try await runProvisioningCheck(
                    provisioning: provisioning,
                    request: ModelProvisioningRequest(modelID: modelID),
                    storageKind: storageKind,
                    connectionType: connectionType
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }

        guard let sessions else {
            return .failure(RunnerError(message: "STT session is not configured"))
        }

        let downloadHandler: ProvisioningHandler = { request in
            let session = try await sessions.resolveSTT(
                STTSessionRequest(descriptor: descriptor)
            )
            let support = try await session.loadModelSupport()
            if support.supportedModels.isEmpty == false,
               support.supportedModels.contains(request.modelID) == false {
                throw RunnerError(message: "Selected STT model is not supported")
            }

            if storageKind == .appSupport {
                let url = await storageClient.installables.localURL(.stt, providerKind, request.modelID)
                guard let url else {
                    throw RunnerError(message: "STT model is missing")
                }
                let size = await healthCheckFileSize(at: url)
                guard size > 0 else {
                    throw RunnerError(message: "STT model is empty")
                }
            }
        }

        let ensureHandler: ProvisioningHandler?
        if storageKind == .system {
            let handler: ProvisioningHandler = { _ in }
            ensureHandler = handler
        } else {
            ensureHandler = nil
        }

        let provisioning = HealthCheckProvisioning(
            download: downloadHandler,
            ensure: ensureHandler,
            pull: storageKind == .providerLocal ? downloadHandler : nil
        )

        do {
            try await runProvisioningCheck(
                provisioning: provisioning,
                request: ModelProvisioningRequest(modelID: modelID),
                storageKind: storageKind,
                connectionType: connectionType
            )
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func checkTTS() async -> Result<Void, Error> {
        guard let ttsSelection = selection.tts, let provider = selection.ttsProvider else {
            return .failure(RunnerError(message: "No TTS configured"))
        }

        let language = ttsSelection.resourceID
        guard language.isEmpty == false else {
            return .failure(RunnerError(message: "No TTS language selected"))
        }

        let voiceID = ttsSelection.params?.voiceID
        let descriptor = ProviderDescriptor(snapshot: provider)
        let storageKind = provider.storageKind
        let connectionType = provider.connectionType

        let normalizedLanguage = baseLanguageCode(from: language)

        if let capabilitySessions {
            guard let session = await capabilitySessions.existingTTSSession() else {
                return .failure(RunnerError(message: "TTS session is not active"))
            }

            do {
                let voices = try await fetchTtsVoices(using: session)
                let matching = voices.filter { voice in
                    baseLanguageCode(from: voice.language) == normalizedLanguage
                }
                guard matching.isEmpty == false else {
                    return .failure(RunnerError(message: "No TTS voices for language \(normalizedLanguage)"))
                }
                if let voiceID, matching.contains(where: { $0.id == voiceID }) == false {
                    return .failure(RunnerError(message: "Selected TTS voice is not installed"))
                }

                let ensureHandler: ProvisioningHandler = { _ in }
                let provisioning = HealthCheckProvisioning(ensure: ensureHandler)

                try await runProvisioningCheck(
                    provisioning: provisioning,
                    request: ModelProvisioningRequest(modelID: language, variant: voiceID),
                    storageKind: storageKind,
                    connectionType: connectionType
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }

        guard let sessions else {
            return .failure(RunnerError(message: "TTS session is not configured"))
        }

        let ensureHandler: ProvisioningHandler = { _ in
            let session = try await sessions.resolveTTS(
                TTSSessionRequest(descriptor: descriptor)
            )
            let voices = try await session.listVoices()
            let matching = voices.filter { voice in
                baseLanguageCode(from: voice.language) == normalizedLanguage
            }
            guard matching.isEmpty == false else {
                throw RunnerError(message: "No TTS voices for language \(normalizedLanguage)")
            }
            if let voiceID, matching.contains(where: { $0.id == voiceID }) == false {
                throw RunnerError(message: "Selected TTS voice is not installed")
            }
        }

        let provisioning = HealthCheckProvisioning(ensure: ensureHandler)

        do {
            try await runProvisioningCheck(
                provisioning: provisioning,
                request: ModelProvisioningRequest(modelID: language, variant: voiceID),
                storageKind: storageKind,
                connectionType: connectionType
            )
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func runProvisioningCheck(
        provisioning: HealthCheckProvisioning,
        request: ModelProvisioningRequest,
        storageKind: StorageKind,
        connectionType: ConnectionType
    ) async throws {
        let router = ModelProvisioningRouter(capability: provisioning)
        let stream: AsyncStream<ProvisionEvent>
        do {
            stream = try router.route(request, storageKind: storageKind, connectionType: connectionType)
        } catch let error as ProviderError {
            throw RunnerError(message: error.errorDescription ?? "Provisioning failed")
        } catch let error as RunnerError {
            throw error
        } catch {
            throw RunnerError(message: String(describing: error))
        }

        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            switch event {
            case .failed(let error):
                throw RunnerError(message: error.errorDescription ?? "Provisioning failed")
            case .cancelled:
                throw RunnerError(message: "Provisioning cancelled")
            case .completed:
                return
            default:
                continue
            }
        }

        throw RunnerError(message: "Provisioning stream finished without completion")
    }

    struct HealthCheckProvisioning: ModelProvisioning, Sendable {
        private let downloadHandler: ProvisioningHandler?
        private let ensureHandler: ProvisioningHandler?
        private let pullHandler: ProvisioningHandler?

        init(
            download: ProvisioningHandler? = nil,
            ensure: ProvisioningHandler? = nil,
            pull: ProvisioningHandler? = nil
        ) {
            self.downloadHandler = download
            self.ensureHandler = ensure
            self.pullHandler = pull
        }

        func downloadModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
            perform(handler: downloadHandler, request: request, missingReason: "Download unavailable")
        }

        func ensureModelAvailable(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
            perform(handler: ensureHandler, request: request, missingReason: "Ensure unavailable")
        }

        func pullModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent> {
            perform(handler: pullHandler, request: request, missingReason: "Pull unavailable")
        }

        private func perform(
            handler: ProvisioningHandler?,
            request: ModelProvisioningRequest,
            missingReason: String
        ) -> AsyncStream<ProvisionEvent> {
            AsyncStream { continuation in
                let task = Task<Void, Never> {
                    continuation.yield(.started)
                    do {
                        guard let handler else {
                            throw ProviderError.capabilityUnavailable(missingReason)
                        }
                        try await handler(request)
                        continuation.yield(.completed(.init()))
                    } catch is CancellationError {
                        continuation.yield(.cancelled)
                    } catch let error as ProviderError {
                        continuation.yield(.failed(error))
                    } catch let error as RunnerError {
                        continuation.yield(.failed(.operationFailed(error.message)))
                    } catch {
                        continuation.yield(.failed(.operationFailed(String(describing: error))))
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }
    }
}

private extension SetupHealthRunner {
    func fetchLlmModels(using session: LlmSession) async throws -> [String] {
        let requestID = UUID()
        let stream = await session.events()
        let waiter = Task<[String], Error> {
            try await waitForModelList(stream: stream, requestID: requestID)
        }

        do {
            try await session.listModels(LlmModelListRequest(requestID: requestID))
            let models = try await withTimeout(
                duration: sessionPolicy.requestTimeout,
                message: "Timed out waiting for remote model list"
            ) {
                try await waiter.value
            }
            return models
        } catch {
            waiter.cancel()
            throw error
        }
    }

    func fetchSttModelSupport(using session: SttSession) async throws -> STTModelSupport {
        let requestID = UUID()
        let stream = await session.events()
        let waiter = Task<STTModelSupport, Error> {
            try await waitForModelSupport(stream: stream, requestID: requestID)
        }

        do {
            try await session.listModels(SttModelListRequest(requestID: requestID))
            let support = try await withTimeout(
                duration: sessionPolicy.requestTimeout,
                message: "Timed out waiting for STT model support"
            ) {
                try await waiter.value
            }
            return support
        } catch {
            waiter.cancel()
            throw error
        }
    }

    func fetchTtsVoices(using session: TtsSession) async throws -> [TTSVoice] {
        let requestID = UUID()
        let stream = await session.events()
        let waiter = Task<[TTSVoice], Error> {
            try await waitForVoiceList(stream: stream, requestID: requestID)
        }

        do {
            try await session.listModels(TtsModelListRequest(requestID: requestID))
            let voices = try await withTimeout(
                duration: sessionPolicy.requestTimeout,
                message: "Timed out waiting for TTS voice list"
            ) {
                try await waiter.value
            }
            return voices
        } catch {
            waiter.cancel()
            throw error
        }
    }

    func withTimeout<T: Sendable>(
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

    func waitForModelList(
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

    func waitForModelSupport(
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

    func waitForVoiceList(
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
            case .connected:
                continue
            }
        }
        throw ProviderError.operationFailed("TTS voice list response missing")
    }
}

private func healthCheckFileSize(at url: URL) async -> Int64 {
    await Task<Int64, Never>.detached(priority: .utility) {
        url.size()
    }.value
}

private func baseLanguageCode(from code: String) -> String {
    let lowercased = code.lowercased()
    if let index = lowercased.firstIndex(where: { $0 == "-" || $0 == "_" }) {
        return String(lowercased[..<index])
    }
    return lowercased
}
