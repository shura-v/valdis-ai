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

        static let serverBackedConflictMessage = "Disable the local realtime server to use this provider."

        var isProviderValid: Bool {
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
        case task
        case sessionStateUpdated(SessionState)
        case providerSnapshotsResponse([ProviderSnapshot])
        case selectProvider(UUID?)
        case hydrate(ProviderHydration)
        case mode(ModeReducer.Action)
    }

    @Dependency(\.storageClient) private var storageClient
    @Dependency(\.setupSessions) private var setupSessions

    enum CancelID { case sessionObservation }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                let capability = state.capability
                let sessions = setupSessions
                return .run { send in
                    let stream = sessions.observe(capability)
                    for await sessionState in stream {
                        await send(.sessionStateUpdated(sessionState))
                    }
                }
                .cancellable(id: CancelID.sessionObservation, cancelInFlight: true)

            case let .sessionStateUpdated(sessionState):
                let payload = TaskPayload(
                    capability: state.capability,
                    currentProviderId: sessionState.provider?.id,
                    hydration: providerHydration(for: state.capability, sessionState: sessionState)
                )
                return handleTaskPayload(payload, state: &state)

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

            case .mode:
                return .none
            }
        }
        Scope(state: \State.mode, action: \.mode) {
            ModeReducer()
        }
    }

    private func handleTaskPayload(_ payload: TaskPayload, state: inout State) -> Effect<Action> {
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
    }

    private func providerHydration(
        for capability: Capability,
        sessionState: SessionState
    ) -> ProviderHydration {
        switch capability {
        case .llm:
            guard let provider = sessionState.provider else { return .none }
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
            return .whisper(sessionState.provider?.id)

        case .tts:
            return .apple(sessionState.provider?.id)

        case .history:
            return .none
        }
    }

    private func hasStoredSecret(keychainRef: String) -> Bool {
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
