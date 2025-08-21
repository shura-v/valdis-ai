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
@MainActor
final class AppDependencies: ObservableObject {
    // MARK: Core
    let modelContext: ModelContext
    let settings: AppSettingsType

    init(modelContext: ModelContext, appSettings: AppSettingsType) {
        self.modelContext = modelContext
        self.settings = appSettings
    }

    // MARK: - Repositories (lazy — created on first access)
    lazy var providerInstances = ProviderInstanceRepo(ctx: modelContext)
    lazy var roleSelection    = RoleSelectionRepo(ctx: modelContext)
    lazy var lastInstance     = LastInstanceRepo(ctx: modelContext)
    lazy var lastResource     = LastResourceRepo(ctx: modelContext)
    lazy var installables     = InstallableResourceRepo(ctx: modelContext)

    // MARK: - LLM Facade
    func makeLLMFacade(for instance: ProviderInstance) -> LLMFacadeType {
        LLMFacade(kind: instance.providerKind, baseURL: instance.baseURL, keychainRef: instance.keychainRef)
    }

    func makeLLMFacade(kind: ProviderKind, baseURL: String = "", keychainRef: String = "",  credentials: String = "") -> LLMFacadeType {
        LLMFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef, credentials: credentials)
    }

    // MARK: - STT Facade
    func makeSTTFacade(for instance: ProviderInstance) -> STTFacadeType {
        STTFacade(kind: instance.providerKind, baseURL: instance.baseURL, keychainRef: instance.keychainRef)
    }

    func makeSTTFacade(kind: ProviderKind, baseURL: String = "", keychainRef: String = "", credentials: String = "") -> STTFacadeType {
        STTFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef, credentials: credentials)
    }
    
    // MARK: - TTS Facade
    func makeTTSFacade(for instance: ProviderInstance) -> TTSFacadeType {
        TTSFacade(kind: instance.providerKind, baseURL: instance.baseURL, keychainRef: instance.keychainRef, credentials: "")
    }

    func makeTTSFacade(kind: ProviderKind, baseURL: String = "", keychainRef: String = "", credentials: String = "") -> TTSFacadeType {
        TTSFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef, credentials: credentials)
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
    ) {
        _ = roleSelection.apply(
            capability: capability,
            instanceId: instanceId,
            resourceID: resourceID,
            params: params,
            clearParams: clearParams
        )
 
        let kind = providerInstances.get(id: instanceId)?.providerKind ?? providerKind
        lastInstance.upsert(
            capability: capability,
            providerKind: kind,
            lastInstanceId: instanceId
        )

        if let r = resourceID {
            _ = lastResource.upsert(
                instanceId: instanceId,
                resourceID: r,
                params: params,
                clearParams: clearParams
            )
        }
    }
}
