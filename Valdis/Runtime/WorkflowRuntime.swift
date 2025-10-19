//
//  WorkflowRuntime.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation
import Logging

actor WorkflowRuntime {
    private let deps: AppDependencies
    private let sessionFactory: SessionFactory
    private let log = Logger(label: "WorkflowRuntime")

    init(
        deps: AppDependencies,
        sessionFactory: SessionFactory? = nil
    ) {
        self.deps = deps
        if let sessionFactory {
            self.sessionFactory = sessionFactory
        } else {
            self.sessionFactory = SessionFactory(deps: deps)
        }
    }

    func run(_ intent: AppIntent) async -> AsyncStream<RuntimeEvent> {
        let graph = map(intent: intent)
        return await handle(graphIntent: graph)
    }

    private func map(intent: AppIntent) -> GraphIntent {
        switch intent {
        case let .initEnvironment(initIntent):
            return .initEnvironment(map(initEnvironmentIntent: initIntent))
        case let .llm(llm):
            return .llm(map(llmIntent: llm))
        case let .stt(stt):
            return .stt(map(sttIntent: stt))
        case let .tts(tts):
            return .tts(map(ttsIntent: tts))
        }
    }

    private func map(initEnvironmentIntent: InitEnvironmentAppIntent) -> InitEnvironmentGraphIntent {
        switch initEnvironmentIntent {
        case .bootstrapSelections:
            return .bootstrapSelections
        }
    }

    private func resolveLLMSession(
        descriptor: ProviderDescriptor,
        secretOverride: String?
    ) async throws -> ProviderSession<any LLMProvider> {
        if let override = secretOverride {
            if override.isEmpty {
                return try await resolveLLMSessionWithoutCredentials(descriptor: descriptor)
            }
            var overrideDescriptor = descriptor
            overrideDescriptor.keychainRef = ""
            overrideDescriptor.credentials = override
            guard let session = await sessionFactory.get(
                LLMProvider.self,
                descriptor: overrideDescriptor
            ) else {
                throw SessionFactoryError.providerUnavailable(
                    "Unable to resolve provider with inline credentials"
                )
            }
            return session
        }

        if descriptor.keychainRef.isEmpty == false {
            var keychainDescriptor = descriptor
            keychainDescriptor.credentials = nil
            guard let session = await sessionFactory.get(
                LLMProvider.self,
                descriptor: keychainDescriptor
            ) else {
                throw SessionFactoryError.providerUnavailable(
                    "Unable to resolve provider for keychain reference \(descriptor.keychainRef)"
                )
            }
            return session
        }

        return try await resolveLLMSessionWithoutCredentials(descriptor: descriptor)
    }

    private func resolveLLMSessionWithoutCredentials(
        descriptor: ProviderDescriptor
    ) async throws -> ProviderSession<any LLMProvider> {
        var fallbackDescriptor = descriptor
        fallbackDescriptor.keychainRef = ""
        fallbackDescriptor.credentials = descriptor.credentials ?? ""
        guard let session = await sessionFactory.get(
            LLMProvider.self,
            descriptor: fallbackDescriptor
        ) else {
            throw SessionFactoryError.providerUnavailable(
                "Unable to resolve provider without credentials"
            )
        }
        return session
    }

    private func map(llmIntent: LLMAppIntent) -> LLMGraphIntent {
        switch llmIntent {
        case let .listModels(payload):
            return .listModels(payload)
        case let .selectModel(payload):
            return .selectModel(payload)
        case let .probeProvider(payload):
            return .probeProvider(payload)
        case let .configureProvider(payload):
            return .configureProvider(payload)
        case let .configureServerBacked(payload):
            return .configureServerBacked(payload)
        }
    }

    private func map(sttIntent: STTAppIntent) -> STTGraphIntent {
        switch sttIntent {
        case let .loadModelSupport(payload):
            return .loadModelSupport(payload)
        case let .applySelection(payload):
            return .applySelection(payload)
        case let .validateSelection(payload):
            return .validateSelection(payload)
        case let .downloadModel(payload):
            return .downloadModel(payload)
        case let .deleteModel(payload):
            return .deleteModel(payload)
        }
    }

    private func map(ttsIntent: TTSAppIntent) -> TTSGraphIntent {
        switch ttsIntent {
        case let .listVoices(payload):
            return .listVoices(payload)
        case let .selectLanguage(payload):
            return .selectLanguage(payload)
        case let .selectVoice(payload):
            return .selectVoice(payload)
        case let .applySelection(payload):
            return .applySelection(payload)
        case let .validateSelection(payload):
            return .validateSelection(payload)
        }
    }

    private func handle(graphIntent: GraphIntent) async -> AsyncStream<RuntimeEvent> {
        switch graphIntent {
        case let .initEnvironment(initEnvironmentIntent):
            return await handle(initEnvironmentIntent: initEnvironmentIntent)
        case let .llm(llmIntent):
            return await handle(llmIntent: llmIntent)
        case let .stt(sttIntent):
            return await handle(sttIntent: sttIntent)
        case let .tts(ttsIntent):
            return await handle(ttsIntent: ttsIntent)
        }
    }

    private func handle(initEnvironmentIntent: InitEnvironmentGraphIntent) async -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            Task {
                switch initEnvironmentIntent {
                case .bootstrapSelections:
                    await handleBootstrapSelections()
                }
                continuation.finish()
            }
        }
    }

    private func handleBootstrapSelections() async {
        log.debug("Bootstrapping selections if needed")
        await ensureLLMSelection()
        await ensureSTTSelection()
        await ensureTTSSelection()
    }

    private func ensureLLMSelection() async {
        let currentSelection = await deps.roleSelection.snapshot(capability: .llm)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await deps.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let connection: ConnectionType
        var baseURL: String = ""
        let providerKind: ProviderKind
        #if os(macOS)
            connection = .remote
            baseURL = ProviderDefaults.LLM.Ollama.localBaseURL
            providerKind = .ollama
        #else
            connection = .mac
            providerKind = .serverBacked
        #endif

        let llmId = await deps.providerInstances.create(
            capability: .llm,
            providerKind: providerKind,
            connection: connection,
            baseURL: baseURL
        )
        await deps.applySelection(
            capability: .llm,
            providerKind: providerKind,
            instanceId: llmId
        )
    }

    private func ensureSTTSelection() async {
        let currentSelection = await deps.roleSelection.snapshot(capability: .stt)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await deps.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let sttId = await deps.providerInstances.create(
            capability: .stt,
            providerKind: .whisper,
            connection: .local
        )
        await deps.applySelection(
            capability: .stt,
            providerKind: .whisper,
            instanceId: sttId
        )
    }

    private func ensureTTSSelection() async {
        let currentSelection = await deps.roleSelection.snapshot(capability: .tts)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await deps.providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

        let ttsId = await deps.providerInstances.create(
            capability: .tts,
            providerKind: .apple,
            connection: .local
        )
        await deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: ttsId
        )
    }

    private func handle(llmIntent: LLMGraphIntent) async -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            Task {
                switch llmIntent {
                case let .listModels(payload):
                    await handleListModels(payload, continuation: continuation)
                case let .selectModel(payload):
                    await handleSelectModel(payload, continuation: continuation)
                case let .probeProvider(payload):
                    await handleProbeProvider(payload, continuation: continuation)
                case let .configureProvider(payload):
                    await handleConfigureProvider(payload, continuation: continuation)
                case let .configureServerBacked(payload):
                    await handleConfigureServerBacked(payload, continuation: continuation)
                }
                continuation.finish()
            }
        }
    }

    private func handle(sttIntent: STTGraphIntent) async -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            Task {
                switch sttIntent {
                case let .loadModelSupport(payload):
                    await handleLoadModelSupport(payload, continuation: continuation)
                case let .applySelection(payload):
                    await handleApplySTTSelection(payload, continuation: continuation)
                case let .validateSelection(payload):
                    await handleValidateSTTSelection(payload, continuation: continuation)
                case let .downloadModel(payload):
                    await handleDownloadModel(payload, continuation: continuation)
                case let .deleteModel(payload):
                    await handleDeleteModel(payload, continuation: continuation)
                }
                continuation.finish()
            }
        }
    }

    private func handle(ttsIntent: TTSGraphIntent) async -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            Task {
                switch ttsIntent {
                case let .listVoices(payload):
                    await handleListVoices(payload, continuation: continuation)
                case let .selectLanguage(payload):
                    await handleSelectLanguage(payload, continuation: continuation)
                case let .selectVoice(payload):
                    await handleSelectVoice(payload, continuation: continuation)
                case let .applySelection(payload):
                    await handleApplySelection(payload, continuation: continuation)
                case let .validateSelection(payload):
                    handleValidateSelection(payload, continuation: continuation)
                }
                continuation.finish()
            }
        }
    }

    private func handleListModels(
        _ payload: LLMListModelsIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        do {
            let session = try await resolveLLMSession(
                descriptor: payload.provider,
                secretOverride: nil
            )
            let models = try await session.listModels()
            continuation.yield(.llmModelsListed(instanceId: payload.instanceId, models: models))
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleSelectModel(
        _ payload: LLMSelectModelIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        await persistSelection(
            capability: .llm,
            providerKind: payload.providerKind,
            instanceId: payload.instanceId,
            resourceID: payload.modelId,
            params: nil,
            clearParams: true
        )
        continuation.yield(
            .llmModelSelected(
                instanceId: payload.instanceId,
                modelId: payload.modelId
            )
        )
    }

    private func handleProbeProvider(
        _ payload: LLMProbeProviderIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        let normalized = payload.baseURL.normalizedURL()
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        do {
            let descriptor = ProviderDescriptor(
                kind: payload.providerKind,
                baseURL: normalized,
                keychainRef: payload.keychainRef
            )
            let session = try await resolveLLMSession(
                descriptor: descriptor,
                secretOverride: nil
            )
            try await session.probeConnection()
            let hasSecret = hasStoredSecret(keychainRef: payload.keychainRef)
            continuation.yield(
                .llmProviderReady(
                    instanceId: payload.instanceId,
                    baseURL: normalized,
                    keychainRef: payload.keychainRef,
                    hasStoredSecret: hasSecret
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleConfigureProvider(
        _ payload: LLMConfigureProviderIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        let normalized = payload.baseURL.normalizedURL()
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        do {
            let descriptor = ProviderDescriptor(
                kind: payload.providerKind,
                baseURL: normalized,
                keychainRef: payload.keychainRef
            )
            let session = try await resolveLLMSession(
                descriptor: descriptor,
                secretOverride: payload.secret
            )
            try await session.probeConnection()

            let secretArgument: String?
            if let secret = payload.secret {
                secretArgument = secret
            } else {
                secretArgument = nil
            }

            _ = await deps.providerInstances.edit(
                id: payload.instanceId,
                baseURL: normalized,
                secret: secretArgument
            )

            await deps.applySelection(
                capability: .llm,
                providerKind: payload.providerKind,
                instanceId: payload.instanceId
            )

            let snapshot = await deps.providerInstances.snapshot(id: payload.instanceId)
            let keychainRef = snapshot?.keychainRef ?? payload.keychainRef
            let hasSecret: Bool
            if let override = payload.secret {
                hasSecret = !override.isEmpty
            } else {
                hasSecret = hasStoredSecret(keychainRef: keychainRef)
            }

            continuation.yield(
                .llmProviderReady(
                    instanceId: payload.instanceId,
                    baseURL: snapshot?.baseURL ?? normalized,
                    keychainRef: keychainRef,
                    hasStoredSecret: hasSecret
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleConfigureServerBacked(
        _ payload: LLMConfigureServerBackedIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        let previousSnapshot = await deps.providerInstances.snapshot(id: payload.instanceId)
        do {
            guard let endpoint = ServerBackedEndpoint(rawValue: payload.baseURL) else {
                throw ServerBackedProvider.Error.missingEndpoint
            }

            let connectionType: ConnectionType
            #if os(iOS)
                connectionType = .mac
            #else
                connectionType = .remote
            #endif

            let metadataPort = payload.port ?? endpoint.port
            log.info(
                "Configuring server-backed provider",
                metadata: [
                    "instanceId": .stringConvertible(payload.instanceId),
                    "baseURL": .string(endpoint.baseURL.absoluteString),
                    "displayHost": .string(endpoint.displayHost),
                    "port": metadataPort.map(Logger.MetadataValue.stringConvertible) ?? .string("nil")
                ]
            )

            _ = await deps.providerInstances.edit(
                id: payload.instanceId,
                baseURL: endpoint.baseURL.absoluteString,
                connection: connectionType
            )

            guard let snapshot = await deps.providerInstances.snapshot(id: payload.instanceId) else {
                throw ServerBackedProvider.Error.missingEndpoint
            }

            log.debug(
                "Persisted realtime endpoint",
                metadata: [
                    "instanceId": .stringConvertible(snapshot.id),
                    "baseURL": .string(snapshot.baseURL),
                    "connection": .string(snapshot.connectionType.rawValue)
                ]
            )

            let descriptor = ProviderDescriptor(
                kind: snapshot.providerKind,
                baseURL: snapshot.baseURL,
                keychainRef: snapshot.keychainRef
            )
            let session = try await resolveLLMSession(
                descriptor: descriptor,
                secretOverride: nil
            )
            try await session.probeConnection()

            await deps.applySelection(
                capability: .llm,
                providerKind: snapshot.providerKind,
                instanceId: snapshot.id
            )

            let currentPort = await MainActor.run { deps.settings.realtimeRemoteServerPort }
            let resolvedPort = payload.port ?? endpoint.port ?? currentPort

            await MainActor.run {
                deps.settings.isUsingLocalRealtimeServer = false
                deps.settings.realtimeRemoteServerHost = endpoint.displayHost
                deps.settings.realtimeRemoteServerPort = resolvedPort
            }

            log.info(
                "Realtime endpoint verified",
                metadata: [
                    "instanceId": .stringConvertible(snapshot.id),
                    "baseURL": .string(snapshot.baseURL)
                ]
            )

            continuation.yield(
                .llmServerBackedConfigured(
                    instanceId: payload.instanceId,
                    baseURL: snapshot.baseURL
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            if let previous = previousSnapshot {
                log.error(
                    "Server-backed configuration failed, restoring previous endpoint",
                    metadata: [
                        "instanceId": .stringConvertible(previous.id),
                        "error": .string(error.localizedDescription)
                    ]
                )
            } else {
                log.error(
                    "Server-backed configuration failed with no previous snapshot",
                    metadata: [
                        "instanceId": .stringConvertible(payload.instanceId),
                        "error": .string(error.localizedDescription)
                    ]
                )
            }

            if let previous = previousSnapshot {
                _ = await deps.providerInstances.edit(
                    id: previous.id,
                    baseURL: previous.baseURL,
                    connection: previous.connectionType
                )
            }

            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleListVoices(
        _ payload: TTSListVoicesIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        do {
            if payload.forceRefresh, payload.provider.kind == .apple {
                await AppleTTSProvider.invalidateVoiceCache()
            }
            var descriptor = payload.provider
            descriptor.credentials = nil
            guard let session = await sessionFactory.get(
                TTSProvider.self,
                descriptor: descriptor
            ) else {
                throw SessionFactoryError.providerUnavailable("Unable to resolve TTS provider")
            }
            let voices = try await session.listVoices()
            let languages = Self.extractLanguages(from: voices)
            continuation.yield(.ttsLanguagesListed(instanceId: payload.instanceId, languages: languages))
            continuation.yield(.ttsVoicesListed(instanceId: payload.instanceId, voices: voices))
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleSelectLanguage(
        _ payload: TTSSelectLanguageIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        await persistSelection(
            capability: .tts,
            providerKind: payload.providerKind,
            instanceId: payload.instanceId,
            resourceID: payload.languageCode,
            params: nil,
            clearParams: true
        )
        continuation.yield(
            .ttsLanguageSelected(
                instanceId: payload.instanceId,
                languageCode: payload.languageCode
            )
        )
    }

    private func handleSelectVoice(
        _ payload: TTSSelectVoiceIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        if payload.voiceId == nil {
            await persistSelection(
                capability: .tts,
                providerKind: payload.providerKind,
                instanceId: payload.instanceId,
                resourceID: nil,
                params: nil,
                clearParams: true
            )
        } else {
            await persistSelection(
                capability: .tts,
                providerKind: payload.providerKind,
                instanceId: payload.instanceId,
                resourceID: nil,
                params: TTSParams(voiceId: payload.voiceId),
                clearParams: false
            )
        }
        continuation.yield(
            .ttsVoiceSelected(
                instanceId: payload.instanceId,
                voiceId: payload.voiceId
            )
        )
    }

    private func handleApplySelection(
        _ payload: TTSApplySelectionIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        await persistSelection(
            capability: .tts,
            providerKind: payload.providerKind,
            instanceId: payload.instanceId,
            resourceID: payload.languageCode,
            params: TTSParams(voiceId: payload.voiceId),
            clearParams: false
        )
        continuation.yield(
            .ttsLanguageSelected(
                instanceId: payload.instanceId,
                languageCode: payload.languageCode
            )
        )
        continuation.yield(
            .ttsVoiceSelected(
                instanceId: payload.instanceId,
                voiceId: payload.voiceId
            )
        )
    }

    private func persistSelection(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        resourceID: String?,
        params: (any Encodable & Sendable)?,
        clearParams: Bool
    ) async {
        await deps.applySelection(
            capability: capability,
            providerKind: providerKind,
            instanceId: instanceId,
            resourceID: resourceID,
            params: params,
            clearParams: clearParams
        )
    }

    private func handleValidateSelection(
        _ payload: TTSValidateSelectionIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) {
        let isValid = Self.validate(language: payload.languageCode, voiceId: payload.voiceId)
        continuation.yield(.ttsSelectionValidated(instanceId: payload.instanceId, isValid: isValid))
    }

    private func handleLoadModelSupport(
        _ payload: STTLoadModelSupportIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        continuation.yield(.progress(instanceId: payload.instanceId, isActive: true))
        do {
            var descriptor = payload.provider
            descriptor.credentials = nil
            guard let session = await sessionFactory.get(
                STTProvider.self,
                descriptor: descriptor
            ) else {
                throw SessionFactoryError.providerUnavailable("Unable to resolve STT provider")
            }
            let support = await session.loadModelSupport()
            continuation.yield(.sttModelSupportLoaded(instanceId: payload.instanceId, support: support))
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.progress(instanceId: payload.instanceId, isActive: false))
        }
    }

    private func handleApplySTTSelection(
        _ payload: STTApplySelectionIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        await persistSelection(
            capability: .stt,
            providerKind: payload.providerKind,
            instanceId: payload.instanceId,
            resourceID: payload.modelId,
            params: nil,
            clearParams: true
        )
    }

    private func handleValidateSTTSelection(
        _ payload: STTValidateSelectionIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        guard let modelId = payload.modelId, modelId.isEmpty == false else {
            continuation.yield(
                .sttSelectionValidated(
                    instanceId: payload.instanceId,
                    installedSize: 0,
                    isValid: false
                )
            )
            return
        }

        let localURL = await deps.installables.getLocalUrl(
            cap: .stt,
            kind: payload.providerKind,
            resourceID: modelId
        )
        let size = localURL?.size() ?? 0
        continuation.yield(
            .sttSelectionValidated(
                instanceId: payload.instanceId,
                installedSize: size,
                isValid: size > 0
            )
        )
    }

    private func handleDownloadModel(
        _ payload: STTDownloadModelIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        continuation.yield(.sttDownloadStarted(instanceId: payload.instanceId))

        do {
            var descriptor = payload.provider
            descriptor.credentials = nil
            guard let session = await sessionFactory.get(
                STTProvider.self,
                descriptor: descriptor
            ) else {
                throw SessionFactoryError.providerUnavailable("Unable to resolve STT provider")
            }
            let localPath = try await session.download(
                variant: payload.modelId,
                useBackgroundSession: false,
                onProgress: { fraction in
                    continuation.yield(
                        .sttDownloadProgress(
                            instanceId: payload.instanceId,
                            fraction: fraction
                        )
                    )
                }
            )

            await deps.installables.edit(
                capability: .stt,
                kind: payload.provider.kind,
                resourceID: payload.modelId,
                localPath: localPath
            )

            let size = localPath.size()
            continuation.yield(
                .sttDownloadFinished(
                    instanceId: payload.instanceId,
                    installedSize: size
                )
            )
            continuation.yield(
                .sttSelectionValidated(
                    instanceId: payload.instanceId,
                    installedSize: size,
                    isValid: size > 0
                )
            )
        } catch is CancellationError {
            continuation.yield(.sttDownloadCancelled(instanceId: payload.instanceId))
        } catch {
            continuation.yield(
                .error(
                    instanceId: payload.instanceId,
                    message: error.localizedDescription
                )
            )
            continuation.yield(.sttDownloadCancelled(instanceId: payload.instanceId))
        }
    }

    private func handleDeleteModel(
        _ payload: STTDeleteModelIntent,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        let removed = await deps.installables.delete(
            capability: .stt,
            kind: payload.providerKind,
            resourceID: payload.modelId
        )

        if removed {
            continuation.yield(.sttModelDeleted(instanceId: payload.instanceId))
        }

        continuation.yield(
            .sttSelectionValidated(
                instanceId: payload.instanceId,
                installedSize: 0,
                isValid: false
            )
        )
    }

    private func hasStoredSecret(keychainRef: String) -> Bool {
        guard keychainRef.isEmpty == false else { return false }
        do {
            let stored = try SecretRepo.shared.get(for: keychainRef)
            return stored?.isEmpty == false
        } catch {
            return false
        }
    }

    private static func extractLanguages(from voices: [TTSVoice]) -> [String] {
        var baseCodes: Set<String> = []
        for voice in voices {
            baseCodes.insert(baseLanguageCode(voice.language))
        }
        return baseCodes.sorted()
    }

    private static func baseLanguageCode(_ code: String) -> String {
        let lower = code.lowercased()
        if let dash = lower.firstIndex(of: "-") {
            return String(lower[..<dash])
        }
        return lower
    }

    private static func validate(language: String?, voiceId: String?) -> Bool {
        guard let language, !language.isEmpty else { return false }
        guard let voiceId, !voiceId.isEmpty else { return false }
        return true
    }
}
