//
//  WhisperProviderSetupFeature.swift
//  Valdis
//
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

    var body: some ReducerOf<Self> {
        Reduce { state, action in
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
}
