//
//  WhisperProviderSetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-30.
//

import ComposableArchitecture
import Foundation

@Reducer
struct WhisperProviderSetupFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var isValid: Bool = false
    }

    enum Action: Equatable {
        case loadInitial(UUID?)
        case reset
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .loadInitial(instanceId):
            state.instanceId = instanceId
            state.isValid = instanceId != nil
            return .none

        case .reset:
            state = State()
            return .none
        }
    }
}
