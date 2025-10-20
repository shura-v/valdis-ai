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
        var mode: Mode = .none

        var isProviderValid: Bool {
            switch mode {
            case .none:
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

    @CasePathable
    @dynamicMemberLookup
    enum Mode: Equatable {
        case none
        case ollama(OllamaSetupFeature.State)
        case serverBacked(ServerBackedSetupFeature.State)
        case apple(AppleProviderSetupFeature.State)
        case whisper(WhisperProviderSetupFeature.State)
    }

    @CasePathable
    @dynamicMemberLookup
    enum ModeAction: Equatable {
        case ollama(OllamaSetupFeature.Action)
        case serverBacked(ServerBackedSetupFeature.Action)
        case apple(AppleProviderSetupFeature.Action)
        case whisper(WhisperProviderSetupFeature.Action)
    }

    enum ProviderHydration: Equatable {
        case none
        case ollama(OllamaSetupFeature.InitialPayload)
        case serverBacked(ServerBackedSetupFeature.InitialPayload)
        case apple(UUID?)
        case whisper(UUID?)
    }

    enum Action: Equatable {
        case hydrate(ProviderHydration)
        case mode(ModeAction)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .hydrate(payload):
                switch payload {
                case .none:
                    state.providerKind = nil
                    state.mode = .none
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
    @Reducer
    struct ModeReducer {
        typealias State = Mode
        typealias Action = ModeAction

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
}
