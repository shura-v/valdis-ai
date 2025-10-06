//
//  AppDependencies.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import SwiftData

/// Unified application dependency container.
/// Holds services/repositories and facade factories.
final class AppDependencies: ObservableObject {
    // MARK: Core
    let modelContainer: ModelContainer
    let settings: AppSettingsType

    init(container: ModelContainer, appSettings: AppSettingsType) {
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

    lazy var historyWriter = HistoryWriter(
        conversations: conversations,
        messages: messages
    )

    func bootstrapSelectionsIfNeeded(_ selection: SelectionContext) async {
        if selection.llmProvider == nil {
            let connection: ConnectionType
            var baseURL: String = ""
            #if os(macOS)
            connection = .remote
            baseURL = ProviderDefaults.LLM.Ollama.localBaseURL
            #else
            connection = .mac
            #endif

            let llmId = await providerInstances.create(
                capability: .llm,
                providerKind: .ollama,
                connection: connection,
                baseURL: baseURL
            )
            await applySelection(
                capability: .llm,
                providerKind: .ollama,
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

    func makeLLMFacade(for instance: ProviderInstance) -> LLMFacadeType {
        LLMFacade(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
    }

    func makeLLMFacade(kind: ProviderKind, baseURL: String = "", keychainRef: String = "", credentials: String = "")
        -> LLMFacadeType
    {
        LLMFacade(
            kind: kind,
            baseURL: baseURL,
            keychainRef: keychainRef,
            credentials: credentials
        )
    }

    // MARK: - STT Facade
    func makeSTTFacade(for instance: ProviderInstance) -> STTFacadeType {
        STTFacade(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
    }

    func makeSTTFacade(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String = ""
    ) -> STTFacadeType {
        STTFacade(
            kind: kind,
            baseURL: baseURL,
            keychainRef: keychainRef,
            credentials: credentials
        )
    }

    // MARK: - TTS Facade
    func makeTTSFacade(for instance: ProviderInstance) async -> TTSFacadeType {
        await TTSFacade(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            credentials: ""
        )
    }

    func makeTTSFacade(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String = ""
    ) async -> TTSFacadeType {
        await TTSFacade(
            kind: kind,
            baseURL: baseURL,
            keychainRef: keychainRef,
            credentials: credentials
        )
    }

    @MainActor
    func acquireCurrentLLM(from selection: SelectionContext) -> (
        facade: any LLMFacadeType, RoleSelectionSnapshot<LLMParams>
    )? {
        guard let llmProviderSel = selection.llm, let inst = selection.llmProvider
        else { return nil }
        return (makeLLMFacade(for: inst), llmProviderSel)
    }

    @MainActor
    func acquireCurrentSTT(from selection: SelectionContext) -> (
        facade: any STTFacadeType, RoleSelectionSnapshot<STTParams>
    )? {
        guard let sttSel = selection.stt, let inst = selection.sttProvider
        else { return nil }
        return (makeSTTFacade(for: inst), sttSel)
    }

    @MainActor
    func acquireCurrentTTS(from selection: SelectionContext) async -> (
        facade: any TTSFacadeType, RoleSelectionSnapshot<TTSParams>
    )? {
        guard let ttsSel = selection.tts, let inst = selection.ttsProvider
        else { return nil }
        return (await makeTTSFacade(for: inst), ttsSel)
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
    @MainActor
    func applySelection(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        resourceID: String? = nil,
        params: (any Encodable)? = nil,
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
