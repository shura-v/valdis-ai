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

    func bootstrapSelectionsIfNeeded() async {
        await ensureLLMSelection()
        await ensureSTTSelection()
        await ensureTTSSelection()
    }

    private func ensureLLMSelection() async {
        let currentSelection = await roleSelection.snapshot(capability: .llm)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await providerInstances.snapshot(id: record.instanceId)) != nil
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

    private func ensureSTTSelection() async {
        let currentSelection = await roleSelection.snapshot(capability: .stt)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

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

    private func ensureTTSSelection() async {
        let currentSelection = await roleSelection.snapshot(capability: .tts)
        let hasProvider: Bool
        if let record = currentSelection {
            hasProvider = (await providerInstances.snapshot(id: record.instanceId)) != nil
        } else {
            hasProvider = false
        }

        guard hasProvider == false else { return }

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

    func makeLLMProvider(for instance: ProviderInstance) throws -> any LLMProvider {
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

    @MainActor
    func acquireCurrentLLM(from selection: SelectionContext) -> (any LLMProvider)? {
        guard let inst = selection.llmProvider else { return nil }
        guard let provider = try? makeLLMProvider(for: inst) else { return nil }
        return provider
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
