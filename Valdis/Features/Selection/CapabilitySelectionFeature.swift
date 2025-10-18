//
//  CapabilitySelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import ComposableArchitecture

struct CapabilitySelectionFeature: Reducer {
    struct State: Equatable {
        var tts = TTSSelectionFeature.State()
    }

    @CasePathable
    enum Action: Equatable {
        case tts(TTSSelectionFeature.Action)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.tts, action: \.tts) {
            TTSSelectionFeature()
        }
    }
}
