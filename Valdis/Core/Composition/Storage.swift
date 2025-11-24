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
    let context: LlmRealtimeContext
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
    lazy var messageStore = MessageStore(modelContainer: modelContainer)
    lazy var tempConversations = TempConversationRepo(modelContainer: modelContainer)
    lazy var tempMessages = TempMessageRepo(modelContainer: modelContainer)
    lazy var historyState = HistoryStateRepo(modelContainer: modelContainer)

    // MARK: - Apply & remember (single entry point for UI)
    /// Applies a selection for the given capability and synchronously updates LastInstance/LastResource.
    /// - Parameters:
    ///   - capability: Role (.llm / .stt / .tts).
    ///   - providerKind: Hint to resolve LastInstance if no active selection exists yet.
    ///   - instanceId: If provided, use this instance; otherwise use active RoleSelection or LastInstance for the given `providerKind`.
    ///   - resourceID: If `nil` — do not change the resource; if an empty string `""` — clear the resource.
    ///   - languageCode: If `nil` — do not change language; otherwise overwrite preferred language for the capability.
    ///   - params: If `nil` — do not change parameters; otherwise repositories will JSON-encode them.
    ///   - clearParams: If `true` — clear parameters (empty JSON), regardless of `params`.
    func applySelection(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        resourceID: String? = nil,
        languageCode: String? = nil,
        params: (any Encodable & Sendable)? = nil,
        clearParams: Bool = false
    ) async {
        await roleSelection.apply(
            capability: capability,
            instanceId: instanceId,
            resourceID: resourceID,
            languageCode: languageCode,
            params: params,
            clearParams: clearParams
        )

        let kind = await providerInstances.getKind(id: instanceId) ?? providerKind

        await lastInstance.upsert(
            capability: capability,
            providerKind: kind,
            lastInstanceId: instanceId
        )

        let shouldUpdateLastResource = resourceID != nil || params != nil || clearParams
        if shouldUpdateLastResource {
            let resolvedResourceID: String
            if let resourceID {
                resolvedResourceID = resourceID
            } else if let selection = await roleSelection.snapshot(capability: capability) {
                resolvedResourceID = selection.resourceID
            } else {
                resolvedResourceID = ""
            }
            await lastResource.upsert(
                instanceId: instanceId,
                resourceID: resolvedResourceID,
                params: params,
                clearParams: clearParams
            )
        }
    }
}
