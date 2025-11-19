//
//  CapabilitySetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-30.
//

import ComposableArchitecture
import Foundation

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

        static let serverBackedConflictMessage = "Disable the local realtime server to use this provider."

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
                case let .ollama(childState):
                    return childState.instanceId == selectedInstanceId
                case let .serverBacked(childState):
                    return childState.instanceId == selectedInstanceId
                default:
                    return false
                }

            case .stt:
                if case let .whisper(childState) = mode {
                    return childState.isValid
                }
                return false

            case .tts:
                if case let .apple(childState) = mode {
                    return childState.isValid
                }
                return false
            }
        }
    }

    enum ProviderHydration: Equatable {
        case none
        case ollama(OllamaSetupFeature.InitialPayload)
        case serverBacked(ServerBackedSetupFeature.InitialPayload)
        case apple(UUID?)
        case whisper(UUID?)
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case selectProvider(UUID?)
        case hydrate(ProviderHydration)
        case mode(ModeReducer.Action)
    }

    @Dependency(\.storageClient) private var storageClient

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .none

            case let .capabilityEntryUpdated(entry):
                state.capabilityEntry = entry
                if state.pendingProviderId == entry.selection?.instanceId {
                    state.pendingProviderId = nil
                }
                let target = state.pendingProviderId ?? entry.selection?.instanceId
                return applySelectionTarget(target, state: &state)

            case let .selectProvider(selection):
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

            case let .hydrate(payload):
                switch payload {
                case .none:
                    state.providerKind = nil
                    state.mode = .idle
                    return .none

                case let .ollama(initial):
                    state.providerKind = .ollama
                    state.mode = .ollama(OllamaSetupFeature.State())
                    return .send(.mode(.ollama(.loadInitial(initial))))

                case let .serverBacked(initial):
                    state.providerKind = .serverBacked
                    state.mode = .serverBacked(ServerBackedSetupFeature.State())
                    return .send(.mode(.serverBacked(.loadInitial(initial))))

                case let .apple(instanceId):
                    state.providerKind = .apple
                    state.mode = .apple(AppleProviderSetupFeature.State())
                    return .send(.mode(.apple(.loadInitial(instanceId))))

                case let .whisper(instanceId):
                    state.providerKind = .whisper
                    state.mode = .whisper(WhisperProviderSetupFeature.State())
                    return .send(.mode(.whisper(.loadInitial(instanceId))))
                }

            case .mode:
                return .none
            }
        }
        Scope(state: \State.mode, action: \.mode) {
            ModeReducer()
        }
    }
}

private extension CapabilitySetupFeature {
    func applySelectionTarget(_ target: UUID?, state: inout State) -> Effect<Action> {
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

    func providerHydration(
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

            case .serverBacked:
                return .serverBacked(
                    .init(
                        instanceId: provider.id,
                        baseURL: provider.baseURL,
                        isPersisted: provider.baseURL.nonEmpty != nil
                    )
                )

            default:
                return .none
            }

        case .stt:
            return .whisper(snapshot?.id)

        case .tts:
            return .apple(snapshot?.id)
        }
    }

    func hasStoredSecret(keychainRef: String) -> Bool {
        guard keychainRef.isEmpty == false else { return false }
        let stored = try? SecretRepo.shared.get(for: keychainRef)
        return stored?.isEmpty == false
    }

    func selectionWrite(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        remembered: LastResourceSnapshot?
    ) -> StorageSelectionWrite {
        switch capability {
        case .llm:
            let rememberedId = remembered?.resourceID.nonEmpty
            let llmParams = remembered?.decodeParams(LLMParams.self)
            let params: StorageSelectionParams = llmParams.map { .llm($0) } ?? .none
            return StorageSelectionWrite(
                capability: capability,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: rememberedId ?? "",
                params: params,
                clearParams: rememberedId == nil || llmParams == nil
            )

        case .stt:
            let rememberedId = remembered?.resourceID.nonEmpty
            let sttParams = remembered?.decodeParams(STTParams.self)
            let params: StorageSelectionParams = sttParams.map { .stt($0) } ?? .none
            return StorageSelectionWrite(
                capability: capability,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: rememberedId ?? "",
                params: params,
                clearParams: sttParams == nil
            )

        case .tts:
            let language = remembered?.resourceID.nonEmpty
            let voiceParams = remembered?.decodeParams(TTSParams.self)
            let params: StorageSelectionParams = voiceParams.map { .ttsVoice($0) } ?? .none
            return StorageSelectionWrite(
                capability: capability,
                providerKind: providerKind,
                instanceId: instanceId,
                resourceID: language ?? "",
                params: params,
                clearParams: voiceParams == nil
            )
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
        case serverBacked(ServerBackedSetupFeature.State)
        case apple(AppleProviderSetupFeature.State)
        case whisper(WhisperProviderSetupFeature.State)
    }

    @CasePathable
    enum Action: Equatable {
        case ollama(OllamaSetupFeature.Action)
        case serverBacked(ServerBackedSetupFeature.Action)
        case apple(AppleProviderSetupFeature.Action)
        case whisper(WhisperProviderSetupFeature.Action)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.ollama, action: \.ollama) {
            OllamaSetupFeature()
        }

        Scope(state: \.serverBacked, action: \.serverBacked) {
            ServerBackedSetupFeature()
        }

        Scope(state: \.apple, action: \.apple) {
            AppleProviderSetupFeature()
        }

        Scope(state: \.whisper, action: \.whisper) {
            WhisperProviderSetupFeature()
        }
    }
}
