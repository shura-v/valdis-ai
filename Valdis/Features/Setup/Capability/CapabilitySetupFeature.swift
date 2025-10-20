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
        var mode: ModeReducer.State?

        var isProviderValid: Bool {
            guard let mode else { return false }

            switch mode {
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

    enum Action: Equatable {
        case hydrate(ProviderHydration)
        case mode(ModeReducer.Action)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .hydrate(payload):
                switch payload {
                case .none:
                    state.providerKind = nil
                    state.mode = nil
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
        .ifLet(\State.mode, action: \.mode) {
            ModeReducer()
        }
    }
}

@Reducer(state: .equatable, action: .equatable)
enum ModeReducer {
    case ollama(OllamaSetupFeature)
    case serverBacked(ServerBackedSetupFeature)
    case apple(AppleProviderSetupFeature)
    case whisper(WhisperProviderSetupFeature)
}
