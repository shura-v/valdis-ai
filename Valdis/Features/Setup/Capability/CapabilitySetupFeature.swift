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
        var currentProviderId: UUID?
        var lastHydration: ProviderHydration?
        var isLocalRealtimeServerEnabled: Bool = false

        static let serverBackedConflictMessage = "Disable the local server to use this provider."

        var hasServerBackedConflict: Bool {
            capability == .llm && providerKind == .serverBacked && isLocalRealtimeServerEnabled
        }

        var isProviderValid: Bool {
            guard hasServerBackedConflict == false else { return false }
            switch mode {
            case .idle:
                return false
            case let .ollama(state):
                return state.isValid
            case let .serverBacked(state):
                return state.isValid
            case let .apple(state):
                return state.isValid
            case let .whisper(state):
                return state.isValid
            }
        }

        var providerValidationError: String? {
            guard hasServerBackedConflict else { return nil }
            return Self.serverBackedConflictMessage
        }
    }

    enum ProviderHydration: Equatable {
        case none
        case ollama(OllamaSetupFeature.InitialPayload)
        case serverBacked(ServerBackedSetupFeature.InitialPayload)
        case apple(UUID?)
        case whisper(UUID?)
    }

    struct TaskPayload: Equatable {
        var capability: Capability
        var currentProviderId: UUID?
        var hydration: ProviderHydration
    }

    @CasePathable
    enum Action: Equatable {
        case task(TaskPayload)
        case providerSnapshotsResponse([ProviderSnapshot])
        case selectProvider(UUID?)
        case hydrate(ProviderHydration)
        case syncLocalServer(Bool)
        case mode(ModeReducer.Action)
    }

    @Dependency(\.storageClient) private var storageClient

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .task(payload):
                state.currentProviderId = payload.currentProviderId
                if state.pendingProviderId == payload.currentProviderId {
                    state.pendingProviderId = nil
                }

                let target = state.pendingProviderId ?? payload.currentProviderId
                if state.selectedProviderId != target {
                    state.selectedProviderId = target
                }

                var effects: [Effect<Action>] = []

                if state.lastHydration != payload.hydration {
                    state.lastHydration = payload.hydration
                    effects.append(.send(.hydrate(payload.hydration)))
                }

                let capability = payload.capability
                let storage = storageClient

                effects.append(
                    .run { [capability, storage] send in
                        let snapshots = await storage.providerInstances.list(capability)
                            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
                        await send(.providerSnapshotsResponse(snapshots))
                    }
                )

                return .merge(effects)

            case let .providerSnapshotsResponse(snapshots):
                state.providerSnapshots = snapshots

                let target = state.pendingProviderId ?? state.currentProviderId
                if let target, snapshots.contains(where: { $0.id == target }) {
                    if state.selectedProviderId != target {
                        state.selectedProviderId = target
                    }
                } else {
                    if state.selectedProviderId != state.pendingProviderId ?? state.currentProviderId {
                        state.selectedProviderId = state.pendingProviderId ?? state.currentProviderId
                    }
                }
                return .none

            case let .selectProvider(selection):
                guard let instanceId = selection else { return .none }

                if state.currentProviderId == instanceId {
                    state.pendingProviderId = nil
                    state.selectedProviderId = instanceId
                    return .none
                }

                guard let snapshot = state.providerSnapshots.first(where: { $0.id == instanceId }) else {
                    state.selectedProviderId = state.pendingProviderId ?? state.currentProviderId
                    return .none
                }

                state.pendingProviderId = instanceId
                state.selectedProviderId = instanceId

                guard !(state.capability == .llm &&
                    snapshot.kind == .serverBacked &&
                    state.isLocalRealtimeServerEnabled)
                else {
                    return .none
                }

                let capability = state.capability
                let storage = storageClient
                return .run { [capability, storage] _ in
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

            case let .syncLocalServer(isEnabled):
                guard state.isLocalRealtimeServerEnabled != isEnabled else { return .none }
                state.isLocalRealtimeServerEnabled = isEnabled
                return .none

            case .mode:
                return .none
            }
        }
        Scope(state: \State.mode, action: \.mode) {
            ModeReducer()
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
