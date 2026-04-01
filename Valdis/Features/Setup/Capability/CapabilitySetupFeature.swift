//
//  CapabilitySetupFeature.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct CapabilitySetupFeature {
    @ObservableState
    struct State: Equatable {
        var capability: Capability
        var providerKind: ProviderKind?
        var mode: ModeReducer.State = .idle
        var capabilityEntry: CapabilityStore.State.Entry = .init()
        var selectedProviderId: UUID?
        var pendingProviderId: UUID?
        var lastHydration: ProviderHydration?
        var availableLanguages: [String] = []
        var selectedLanguageCode: String = ""
        var isLoadingLanguages: Bool = false

        static let serverBackedConflictMessage = "Disable local realtime server to use this provider."

        func isProviderConfigured(sessionState: SessionState?) -> Bool {
            switch capability {
            case .llm:
                guard
                    let selectionRecord = capabilityEntry.selection,
                    selectionRecord.capability == capability
                else {
                    return false
                }
                let selectedInstanceId = selectionRecord.instanceId

                guard
                    let sessionState,
                    sessionState.capability == capability,
                    sessionState.provider?.id == selectedInstanceId,
                    sessionState.phase == .connected
                else {
                    return false
                }

                switch mode {
                case .ollama(let childState):
                    #if os(iOS)
                        return false
                    #else
                        return childState.instanceId == selectedInstanceId
                    #endif
                case .openAICompatible(let childState):
                    return childState.instanceId == selectedInstanceId
                case .anthropic(let childState):
                    return childState.instanceId == selectedInstanceId
                case .serverBacked(let childState):
                    return childState.instanceId == selectedInstanceId
                case .apple(let childState):
                    return childState.instanceId == selectedInstanceId
                default:
                    return false
                }

            case .stt:
                if case .whisper(let childState) = mode {
                    return childState.isValid
                }
                return false

            case .tts:
                if case .apple(let childState) = mode {
                    return childState.isValid
                }
                if case .ttsKit(let childState) = mode {
                    return childState.isValid
                }
                return false
            }
        }
    }

    enum ProviderHydration: Equatable {
        case none
        case ollama(OllamaSetupFeature.InitialPayload)
        case openAICompatible(OpenAICompatibleSetupFeature.InitialPayload)
        case anthropic(AnthropicSetupFeature.InitialPayload)
        case serverBacked(ServerBackedSetupFeature.InitialPayload)
        case apple(UUID?)
        case whisper(UUID?)
        case ttsKit(UUID?)
    }

    enum LanguagesResponse: Equatable {
        case loaded([String])
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case selectProvider(UUID?)
        case hydrate(ProviderHydration)
        case mode(ModeReducer.Action)
        case loadLanguages
        case languagesResponse(LanguagesResponse)
        case selectLanguage(String)
        case setLanguageFromSettings(String)
    }

    @Dependency(\.storageClient) private var storageClient
    @Dependency(\.appleTTSVoices) private var appleTTSVoices
    @Dependency(\.appSettings) private var appSettings
    @Dependency(\.appSettingsClient) private var appSettingsClient

    private enum CancelID: Hashable {
        case languages
    }
    private let logger = Logger(label: "Setup.CapabilitySetupFeature")

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.capability == .llm else { return .none }
                let hydrateLanguage: Effect<Action> = .run { [appSettings] send in
                    let code = await MainActor.run {
                        appSettings().languageCode
                    }
                    await send(.setLanguageFromSettings(code))
                }
                let loadLanguages = state.availableLanguages.isEmpty ? Effect<Action>.send(.loadLanguages) : .none
                return .merge(hydrateLanguage, loadLanguages)

            case .capabilityEntryUpdated(let entry):
                state.capabilityEntry = entry
                if state.pendingProviderId == entry.selection?.instanceId {
                    state.pendingProviderId = nil
                }
                let target = state.pendingProviderId ?? entry.selection?.instanceId
                return applySelectionTarget(target, state: &state)

            case .selectProvider(let selection):
                guard let instanceId = selection else { return .none }

                guard let snapshot = state.capabilityEntry.providers.first(where: { $0.id == instanceId }) else {
                    return .none
                }

                state.pendingProviderId = instanceId
                let selectionEffect = applySelectionTarget(instanceId, state: &state)

                let capability = state.capability
                let storage = storageClient
                let applyEffect: Effect<Action> = .run { [capability, storage, snapshot, instanceId] _ in
                    let remembered = await storage.lastResource.snapshot(instanceId)
                    let write = selectionWrite(
                        capability: capability,
                        providerKind: snapshot.kind,
                        instanceId: instanceId,
                        remembered: remembered
                    )
                    await storage.selections.apply(write)
                }
                return .concatenate(selectionEffect, applyEffect)

            case .hydrate(let payload):
                switch payload {
                case .none:
                    state.providerKind = nil
                    state.mode = .idle
                    return .none

                case .ollama(let initial):
                    state.providerKind = .ollama
                    state.mode = .ollama(OllamaSetupFeature.State())
                    return .send(.mode(.ollama(.loadInitial(initial))))

                case .openAICompatible(let initial):
                    state.providerKind = .openAICompatible
                    state.mode = .openAICompatible(OpenAICompatibleSetupFeature.State())
                    return .send(.mode(.openAICompatible(.loadInitial(initial))))

                case .anthropic(let initial):
                    state.providerKind = .anthropic
                    state.mode = .anthropic(AnthropicSetupFeature.State())
                    return .send(.mode(.anthropic(.loadInitial(initial))))

                case .serverBacked(let initial):
                    state.providerKind = .serverBacked
                    state.mode = .serverBacked(ServerBackedSetupFeature.State())
                    return .send(.mode(.serverBacked(.loadInitial(initial))))

                case .apple(let instanceId):
                    state.providerKind = .apple
                    state.mode = .apple(AppleProviderSetupFeature.State())
                    return .send(.mode(.apple(.loadInitial(instanceId))))

                case .whisper(let instanceId):
                    state.providerKind = .whisper
                    state.mode = .whisper(WhisperProviderSetupFeature.State())
                    return .send(.mode(.whisper(.loadInitial(instanceId))))

                case .ttsKit(let instanceId):
                    state.providerKind = .ttsKit
                    state.mode = .ttsKit(TtsKitProviderSetupFeature.State())
                    return .send(.mode(.ttsKit(.loadInitial(instanceId))))
                }

            case .mode:
                return .none

            case .loadLanguages:
                guard state.capability == .llm else { return .none }
                state.isLoadingLanguages = true
                return .run { [appleTTSVoices, logger] send in
                    logger.info("tts_languages_load_requested")
                    let voices = await appleTTSVoices.loadVoices(false)
                    let languages = Self.extractLanguages(from: voices)
                    await send(.languagesResponse(.loaded(languages)))
                }
                .cancellable(id: CancelID.languages, cancelInFlight: true)

            case .languagesResponse(let response):
                guard state.capability == .llm else { return .none }
                state.isLoadingLanguages = false
                switch response {
                case .loaded(let codes):
                    state.availableLanguages = codes
                    if state.selectedLanguageCode.isEmpty, let first = codes.first {
                        state.selectedLanguageCode = first
                    }
                    return .none
                }

            case .selectLanguage(let code):
                guard state.capability == .llm else { return .none }
                state.selectedLanguageCode = code
                return .run { [appSettingsClient, code] _ in
                    await appSettingsClient.setLanguageCode(code)
                }

            case .setLanguageFromSettings(let code):
                guard state.capability == .llm else { return .none }
                state.selectedLanguageCode = code
                return .none
            }
        }
        Scope(state: \State.mode, action: \.mode) {
            ModeReducer()
        }
    }
}

extension CapabilitySetupFeature {
    fileprivate func applySelectionTarget(_ target: UUID?, state: inout State) -> Effect<Action> {
        state.selectedProviderId = target
        let snapshot = target.flatMap { id in
            state.capabilityEntry.providers.first { $0.id == id }
        }

        if target != nil, snapshot == nil {
            return .none
        }

        let hydration = providerHydration(for: state.capability, snapshot: snapshot)
        guard state.lastHydration != hydration else { return .none }
        state.lastHydration = hydration
        return .send(.hydrate(hydration))
    }

    fileprivate func providerHydration(
        for capability: Capability,
        snapshot: ProviderSnapshot?
    ) -> ProviderHydration {
        switch capability {
        case .llm:
            guard let provider = snapshot else { return .none }
            switch provider.kind {
            case .ollama:
                let hasSecret = hasStoredSecret(keychainRef: provider.keychainRef)
                return .ollama(
                    .init(
                        instanceId: provider.id,
                        providerKind: provider.kind,
                        baseURL: provider.baseURL.nonEmpty ?? OllamaSetupFeature.State.defaultBaseURL,
                        keychainRef: provider.keychainRef,
                        hasStoredSecret: hasSecret,
                        authKind: provider.authKind
                    )
                )
            case .openAICompatible:
                let hasSecret = hasStoredSecret(keychainRef: provider.keychainRef)
                let kind = provider.params.openAICompatibleKind ?? "openai"
                let defaultBase = ProviderDefaults.LLM.OpenAICompatible.baseURL(for: kind)
                return .openAICompatible(
                    .init(
                        instanceId: provider.id,
                        providerKind: provider.kind,
                        baseURL: provider.baseURL.nonEmpty ?? defaultBase,
                        keychainRef: provider.keychainRef,
                        hasStoredSecret: hasSecret,
                        authKind: provider.authKind,
                        openAICompatibleKind: kind,
                        maxPromptTokens: ProviderDefaults.LLM.OpenAICompatible.maxPromptTokens
                    )
                )

            case .anthropic:
                let hasSecret = hasStoredSecret(keychainRef: provider.keychainRef)
                return .anthropic(
                    .init(
                        instanceId: provider.id,
                        providerKind: provider.kind,
                        baseURL: provider.baseURL.nonEmpty ?? ProviderDefaults.LLM.Anthropic.baseURL,
                        keychainRef: provider.keychainRef,
                        hasStoredSecret: hasSecret,
                        authKind: provider.authKind,
                        maxPromptTokens: ProviderDefaults.LLM.Anthropic.maxPromptTokens
                    )
                )

            case .serverBacked:
                let hasSecret = hasStoredSecret(keychainRef: provider.keychainRef)
                return .serverBacked(
                    .init(
                        instanceId: provider.id,
                        baseURL: provider.baseURL,
                        isPersisted: provider.baseURL.nonEmpty != nil,
                        keychainRef: provider.keychainRef,
                        hasStoredSecret: hasSecret,
                        authKind: provider.authKind
                    )
                )

            case .apple:
                return .apple(provider.id)

            default:
                return .none
            }

        case .stt:
            return .whisper(snapshot?.id)

        case .tts:
            switch snapshot?.kind {
            case .ttsKit:
                return .ttsKit(snapshot?.id)
            default:
                return .apple(snapshot?.id)
            }
        }
    }

    fileprivate func hasStoredSecret(keychainRef: String) -> Bool {
        guard keychainRef.isEmpty == false else { return false }
        let stored = try? SecretRepo.shared.get(for: keychainRef)
        return stored?.isEmpty == false
    }

    fileprivate func selectionWrite(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        remembered: LastResourceSnapshot?
    ) -> StorageSelectionWrite {
        switch capability {
        case .llm:
            let rememberedId = remembered?.resourceID.nonEmpty
            let llmParams = remembered?.decodeParams(LLMParams.self)
            let params: StorageSelectionParams = .llm(llmParams ?? LLMParams())
            return StorageSelectionWrite(
                capability: capability,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: rememberedId ?? "",
                params: params,
                clearParams: false
            )

        case .stt:
            let rememberedId = remembered?.resourceID.nonEmpty
            let sttParams = remembered?.decodeParams(STTParams.self)
            let params: StorageSelectionParams = .stt(sttParams ?? STTParams())
            return StorageSelectionWrite(
                capability: capability,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: rememberedId ?? "",
                params: params,
                clearParams: false
            )

        case .tts:
            let rememberedResourceID = remembered?.resourceID.nonEmpty ?? ""
            let voiceParams = remembered?.decodeParams(TTSParams.self)
            let params: StorageSelectionParams = .ttsVoice(voiceParams ?? TTSParams())
            return StorageSelectionWrite(
                capability: capability,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: rememberedResourceID,
                params: params,
                clearParams: false
            )
        }
    }

    fileprivate static func extractLanguages(from voices: [TTSVoice]) -> [String] {
        var baseCodes: Set<String> = []
        for voice in voices {
            if let code = AppLanguage.normalizedSettingsLanguageIdentifier(voice.language) {
                baseCodes.insert(code)
            }
        }
        return baseCodes.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

}

@Reducer
struct ModeReducer {
    @ObservableState
    @CasePathable
    @dynamicMemberLookup
    enum State: Equatable {
        case idle
        case ollama(OllamaSetupFeature.State)
        case openAICompatible(OpenAICompatibleSetupFeature.State)
        case anthropic(AnthropicSetupFeature.State)
        case serverBacked(ServerBackedSetupFeature.State)
        case apple(AppleProviderSetupFeature.State)
        case whisper(WhisperProviderSetupFeature.State)
        case ttsKit(TtsKitProviderSetupFeature.State)
    }

    @CasePathable
    enum Action: Equatable {
        case ollama(OllamaSetupFeature.Action)
        case openAICompatible(OpenAICompatibleSetupFeature.Action)
        case anthropic(AnthropicSetupFeature.Action)
        case serverBacked(ServerBackedSetupFeature.Action)
        case apple(AppleProviderSetupFeature.Action)
        case whisper(WhisperProviderSetupFeature.Action)
        case ttsKit(TtsKitProviderSetupFeature.Action)
    }

    var body: some ReducerOf<Self> {
        EmptyReducer()
            .ifCaseLet(\.ollama, action: \.ollama) {
                OllamaSetupFeature()
            }
            .ifCaseLet(\.openAICompatible, action: \.openAICompatible) {
                OpenAICompatibleSetupFeature()
            }
            .ifCaseLet(\.anthropic, action: \.anthropic) {
                AnthropicSetupFeature()
            }
            .ifCaseLet(\.serverBacked, action: \.serverBacked) {
                ServerBackedSetupFeature()
            }
            .ifCaseLet(\.apple, action: \.apple) {
                AppleProviderSetupFeature()
            }
            .ifCaseLet(\.whisper, action: \.whisper) {
                WhisperProviderSetupFeature()
            }
            .ifCaseLet(\.ttsKit, action: \.ttsKit) {
                TtsKitProviderSetupFeature()
            }
    }
}
