//
//  AppDependencies.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import SwiftData

/// Unified application dependency container.
/// Holds services/repositories and provider factories.

struct RealtimeDependencies {
    let clientHub: ClientHub
    let socketStore: SocketStore
    let context: LLMProviderRealtimeContext
}

final class AppDependencies: ObservableObject, @unchecked Sendable {
    // MARK: Core
    let modelContainer: ModelContainer
    let settings: AppSettings
    /// NOTE: The container is being dissolved; avoid adding new factories or services here.
    /// Provider sessions are resolved via dedicated factories owned by the runtimes.
    var llmProviderFactoryOverride: ((ProviderInstance) throws -> any LLMProvider)?

    init(container: ModelContainer, appSettings: AppSettings) {
        modelContainer = container
        settings = appSettings
    }

    // MARK: - Repositories (lazy — created on first access)
    lazy var providerInstances = ProviderInstanceRepo(modelContainer: modelContainer)
    lazy var roleSelection = RoleSelectionRepo(modelContainer: modelContainer)
    lazy var lastInstance = LastInstanceRepo(modelContainer: modelContainer)
    lazy var lastResource = LastResourceRepo(modelContainer: modelContainer)
    lazy var installables = InstallableResourceRepo(modelContainer: modelContainer)

    lazy var conversations = ConversationRepo(modelContainer: modelContainer)
    lazy var messages = MessageRepo(modelContainer: modelContainer)

    @MainActor
    func bootstrapSelectionsIfNeeded(_ selection: SelectionContext) async {
        if selection.llmProvider == nil {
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

            let llmId = await providerInstances.create(
                capability: .llm,
                providerKind: providerKind,
                connection: connection,
                baseURL: baseURL
            )
            await applySelection(
                capability: .llm,
                providerKind: providerKind,
                instanceId: llmId
            )
        }

        if selection.sttProvider == nil {
            let sttId = await providerInstances.create(
                capability: .stt,
                providerKind: .whisper,
                connection: .local
            )
            await applySelection(
                capability: .stt,
                providerKind: .whisper,
                instanceId: sttId
            )
        }

        if selection.ttsProvider == nil {
            let ttsId = await providerInstances.create(
                capability: .tts,
                providerKind: .apple,
                connection: .local
            )
            await applySelection(
                capability: .tts,
                providerKind: .apple,
                instanceId: ttsId
            )
        }
    }

    func makeLLMProvider(for instance: ProviderInstance) throws -> any LLMProvider {
        if let override = llmProviderFactoryOverride {
            return try override(instance)
        }
        let descriptor = ProviderDescriptor(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
        return try makeLLMProvider(descriptor: descriptor)
    }

    func makeLLMProvider(descriptor: ProviderDescriptor) throws -> any LLMProvider {
        try ProviderFactory.makeLLM(descriptor: descriptor)
    }

    // MARK: - STT Provider
    func makeSTTProvider(for instance: ProviderInstance) -> any STTProvider {
        let descriptor = ProviderDescriptor(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
        return makeSTTProvider(descriptor: descriptor)
    }

    func makeSTTProvider(descriptor: ProviderDescriptor) -> any STTProvider {
        try! ProviderFactory.makeSTT(descriptor: descriptor)
    }

    func makeTTSProvider(for instance: ProviderInstance) -> any TTSProvider {
        let descriptor = ProviderDescriptor(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
        return makeTTSProvider(descriptor: descriptor)
    }

    func makeTTSProvider(descriptor: ProviderDescriptor) -> any TTSProvider {
        try! ProviderFactory.makeTTS(descriptor: descriptor)
    }

    @MainActor
    func acquireCurrentLLM(from selection: SelectionContext) -> (any LLMProvider)? {
        guard let inst = selection.llmProvider else { return nil }
        guard let provider = try? makeLLMProvider(for: inst) else { return nil }
        return provider
    }

    @MainActor
    func acquireCurrentSTT(from selection: SelectionContext) -> (any STTProvider)? {
        guard let inst = selection.sttProvider else { return nil }
        return makeSTTProvider(for: inst)
    }

    @MainActor
    func acquireCurrentTTS(from selection: SelectionContext) -> (any TTSProvider)? {
        guard let inst = selection.ttsProvider else { return nil }
        return makeTTSProvider(for: inst)
    }

    // MARK: - Apply & remember (single entry point for UI)
    /// Applies a selection for the given capability and synchronously updates LastInstance/LastResource.
    /// - Parameters:
    ///   - capability: Role (.llm / .stt / .tts).
    ///   - providerKind: Hint to resolve LastInstance if no active selection exists yet.
    ///   - instanceId: If provided, use this instance; otherwise use active RoleSelection or LastInstance for the given `providerKind`.
    ///   - resourceID: If `nil` — do not change the resource; if an empty string `""` — clear the resource.
    ///   - params: If `nil` — do not change parameters; otherwise repositories will JSON-encode them.
    ///   - clearParams: If `true` — clear parameters (empty JSON), regardless of `params`.

    func applySelection(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        resourceID: String? = nil,
        params: (any Encodable & Sendable)? = nil,
        clearParams: Bool = false
    ) async {
        await roleSelection.apply(
            capability: capability,
            instanceId: instanceId,
            resourceID: resourceID,
            params: params,
            clearParams: clearParams
        )

        let kind = await providerInstances.getKind(id: instanceId) ?? providerKind

        await lastInstance.upsert(
            capability: capability,
            providerKind: kind,
            lastInstanceId: instanceId
        )

        if let r = resourceID {
            await lastResource.upsert(
                instanceId: instanceId,
                resourceID: r,
                params: params,
                clearParams: clearParams
            )
        }
    }
}
