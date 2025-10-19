//
//  CapabilitySetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-30.
//

import ComposableArchitecture
import Foundation

struct CapabilitySetupFeature: Reducer {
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
    enum Mode: Equatable {
        case none
        case ollama(OllamaSetupFeature.State)
        case serverBacked(ServerBackedSetupFeature.State)
        case apple(AppleProviderSetupFeature.State)
        case whisper(WhisperProviderSetupFeature.State)
    }

    @CasePathable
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
        .ifCaseLet(\State.mode, action: /Action.mode) {
            Scope(state: /State.Mode.ollama, action: /ModeAction.ollama) {
                OllamaSetupFeature()
            }
            Scope(state: /State.Mode.serverBacked, action: /ModeAction.serverBacked) {
                ServerBackedSetupFeature()
            }
            Scope(state: /State.Mode.apple, action: /ModeAction.apple) {
                AppleProviderSetupFeature()
            }
            Scope(state: /State.Mode.whisper, action: /ModeAction.whisper) {
                WhisperProviderSetupFeature()
            }
        }
    }
}
