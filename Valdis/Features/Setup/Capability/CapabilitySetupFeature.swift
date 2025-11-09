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
        var providerSnapshots: [ProviderSnapshot] = []
        var selectedProviderId: UUID?
        var pendingProviderId: UUID?
        var lastHydration: ProviderHydration?
        var selectionRecord: RoleSelectionRecord?

        static let serverBackedConflictMessage = "Disable the local realtime server to use this provider."

        func isProviderConfigured(sessionState: SessionState?) -> Bool {
            switch capability {
            case .llm:
                guard
                    let selectionRecord,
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
        case selectionRecordUpdated(RoleSelectionRecord?)
        case providerSnapshotsResponse([ProviderSnapshot])
        case selectProvider(UUID?)
        case hydrate(ProviderHydration)
        case mode(ModeReducer.Action)
    }

    @Dependency(\.storageClient) private var storageClient
    @Dependency(\.setupSelection) private var setupSelection

    enum CancelID { case selectionObservation }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                let capability = state.capability
                let selectionClient = setupSelection
                let storage = storageClient
                let selectionEffect: Effect<Action> = .run { send in
                    let stream = await selectionClient.observe(capability)
                    for await record in stream {
                        await send(.selectionRecordUpdated(record))
                    }
                }
                .cancellable(id: CancelID.selectionObservation, cancelInFlight: true)

                return .concatenate(
                    makeProviderSnapshotsEffect(capability: capability, storage: storage),
                    selectionEffect
                )

            case let .selectionRecordUpdated(record):
                state.selectionRecord = record
                if state.pendingProviderId == record?.instanceId {
                    state.pendingProviderId = nil
                }
                let target = state.pendingProviderId ?? record?.instanceId
                return applySelectionTarget(target, state: &state)

            case let .providerSnapshotsResponse(snapshots):
                state.providerSnapshots = snapshots
                let target = state.pendingProviderId ?? state.selectionRecord?.instanceId
                return applySelectionTarget(target, state: &state)

            case let .selectProvider(selection):
                guard let instanceId = selection else { return .none }

                if state.selectionRecord?.instanceId == instanceId {
                    state.pendingProviderId = nil
                    return applySelectionTarget(instanceId, state: &state)
                }

                guard let snapshot = state.providerSnapshots.first(where: { $0.id == instanceId }) else {
                    let fallbackTarget = state.pendingProviderId ?? state.selectionRecord?.instanceId
                    return applySelectionTarget(fallbackTarget, state: &state)
                }

                state.pendingProviderId = instanceId
                let selectionEffect = applySelectionTarget(instanceId, state: &state)

                let capability = state.capability
                let storage = storageClient
                let applyEffect: Effect<Action> = .run { [capability, storage, snapshot] _ in
                    await storage.selections.apply(
                        .init(
                            capability: capability,
                            providerKind: snapshot.kind,
                            instanceId: instanceId,
                            resourceID: "",
                            params: .none,
                            clearParams: true
                        )
                    )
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
    func makeProviderSnapshotsEffect(capability: Capability, storage: StorageClient) -> Effect<Action> {
        .run { send in
            let snapshots = await storage.providerInstances.list(capability)
                .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            await send(.providerSnapshotsResponse(snapshots))
        }
    }

    func applySelectionTarget(_ target: UUID?, state: inout State) -> Effect<Action> {
        state.selectedProviderId = target
        let snapshot = target.flatMap { id in state.providerSnapshots.first { $0.id == id } }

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
