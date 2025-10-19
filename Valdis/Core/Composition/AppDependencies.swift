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

        #if os(iOS)
            await syncServerBackedBootstrapState(selection)
        #endif
    }

    #if os(iOS)
        private func syncServerBackedBootstrapState(_ selection: SelectionContext) async {
            let providerId = selection.llm?.instanceId ?? selection.llmProvider?.id
            guard
                let providerId,
                let snapshot = await providerInstances.snapshot(id: providerId),
                snapshot.providerKind == .serverBacked
            else {
                return
            }

            if let provider = selection.llmProvider, provider.id == snapshot.id {
                if provider.baseURL != snapshot.baseURL {
                    provider.baseURL = snapshot.baseURL
                }
                if provider.connectionType != snapshot.connectionType {
                    provider.connectionType = snapshot.connectionType
                }
            }

            guard let endpoint = ServerBackedEndpoint(rawValue: snapshot.baseURL) else {
                return
            }

            applySettings(for: endpoint)
        }

        private func applySettings(for endpoint: ServerBackedEndpoint) {
            let defaultPort = ProviderDefaults.Transport.Realtime.defaultPort
            let localFallback = settings.realtimeLocalServerPort > 0
                ? settings.realtimeLocalServerPort
                : defaultPort
            let remoteFallback = settings.realtimeRemoteServerPort > 0
                ? settings.realtimeRemoteServerPort
                : defaultPort
            let resolvedPort = endpoint.resolvedPort(
                local: localFallback,
                remote: remoteFallback
            )

            if endpoint.isLocal {
                if settings.isUsingLocalRealtimeServer == false {
                    settings.isUsingLocalRealtimeServer = true
                }
                if settings.realtimeLocalServerPort != resolvedPort {
                    settings.realtimeLocalServerPort = resolvedPort
                }
            } else {
                if settings.isUsingLocalRealtimeServer == true {
                    settings.isUsingLocalRealtimeServer = false
                }
                if settings.realtimeRemoteServerHost != endpoint.host {
                    settings.realtimeRemoteServerHost = endpoint.host
                }
                if settings.realtimeRemoteServerPort != resolvedPort {
                    settings.realtimeRemoteServerPort = resolvedPort
                }
            }
        }
    #endif

    func makeLLMProvider(for instance: ProviderInstance) throws -> any LLMProvider {
        if let override = llmProviderFactoryOverride {
            return try override(instance)
        }
        return try ProviderFactory.makeLLM(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
    }

    func makeLLMProvider(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String = ""
    ) throws -> any LLMProvider {
        if credentials.isEmpty {
            return try ProviderFactory.makeLLM(
                kind: kind,
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        } else {
            return try ProviderFactory.makeLLM(
                kind: kind,
                baseURL: baseURL,
                credentials: credentials
            )
        }
    }

    // MARK: - STT Provider
    func makeSTTProvider(for instance: ProviderInstance) -> any STTProvider {
        makeSTTProvider(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
    }

    func makeSTTProvider(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String = ""
    ) -> any STTProvider {
        if credentials.isEmpty {
            return try! ProviderFactory.makeSTT(
                kind: kind,
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        } else {
            return try! ProviderFactory.makeSTT(
                kind: kind,
                baseURL: baseURL,
                credentials: credentials
            )
        }
    }

    func makeTTSProvider(for instance: ProviderInstance) -> any TTSProvider {
        makeTTSProvider(
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            credentials: ""
        )
    }

    func makeTTSProvider(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String = ""
    )  -> any TTSProvider {
        if credentials.isEmpty {
            return try! ProviderFactory.makeTTS(
                kind: kind,
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        } else {
            return try! ProviderFactory.makeTTS(
                kind: kind,
                baseURL: baseURL,
                credentials: credentials
            )
        }
    }

    @MainActor
    func acquireCurrentLLM(from selection: SelectionContext) -> (
        provider: any LLMProvider, RoleSelectionSnapshot<LLMParams>
    )? {
        guard let llmProviderSel = selection.llm, let inst = selection.llmProvider
        else { return nil }
        guard let provider = try? makeLLMProvider(for: inst) else { return nil }
        return (provider, llmProviderSel)
    }

    @MainActor
    func acquireCurrentSTT(from selection: SelectionContext) -> (
        provider: any STTProvider, RoleSelectionSnapshot<STTParams>
    )? {
        guard let sttSel = selection.stt, let inst = selection.sttProvider
        else { return nil }
        return (makeSTTProvider(for: inst), sttSel)
    }

    @MainActor
    func acquireCurrentTTS(from selection: SelectionContext) -> (
        provider: any TTSProvider, RoleSelectionSnapshot<TTSParams>
    )? {
        guard let ttsSel = selection.tts, let inst = selection.ttsProvider
        else { return nil }
        return (makeTTSProvider(for: inst), ttsSel)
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
