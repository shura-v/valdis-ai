//
//  Storage.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import SwiftData

enum StorageConfigurationName {
    static let tempLocal: String = "local-temp"
}

/// Unified application dependency container.
/// Holds services/repositories and provider factories.

struct RealtimeDependencies {
    let clientHub: ClientHub
    let socketStore: SocketStore
    let context: LLMProviderRealtimeContext
}

final class Storage: ObservableObject, @unchecked Sendable {
    // MARK: Core
    let modelContainer: ModelContainer
    /// NOTE: The container is being dissolved; avoid adding new factories or services here.
    /// Provider sessions are resolved via dedicated factories owned by the runtimes.

    init(container: ModelContainer) {
        modelContainer = container
    }

    // MARK: - Repositories (lazy — created on first access)
    lazy var providerInstances = ProviderInstanceRepo(modelContainer: modelContainer)
    lazy var roleSelection = RoleSelectionRepo(modelContainer: modelContainer)
    lazy var lastInstance = LastInstanceRepo(modelContainer: modelContainer)
    lazy var lastResource = LastResourceRepo(modelContainer: modelContainer)
    lazy var installables = InstallableResourceRepo(modelContainer: modelContainer)

    lazy var conversations = ConversationRepo(modelContainer: modelContainer)
    lazy var messages = MessageRepo(modelContainer: modelContainer)
    lazy var tempConversations = TempConversationRepo(modelContainer: modelContainer)
    lazy var tempMessages = TempMessageRepo(modelContainer: modelContainer)

    private func makeLLMProvider(for instance: ProviderInstance) throws -> any LLMProvider {
        let descriptor = ProviderDescriptor(
            id: instance.id,
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            connectionType: instance.connectionType,
            endpointScope: instance.endpointScope,
            authKind: instance.authKind
        )
        return try ProviderFactory.makeLLM(descriptor: descriptor)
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
