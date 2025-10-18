//
//  CapabilitySelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import ComposableArchitecture

struct CapabilitySelectionFeature: Reducer {
    struct State: Equatable {
        var stt = WhisperSelectionFeature.State()
        var tts = TTSSelectionFeature.State()
    }

    @CasePathable
    enum Action: Equatable {
        case stt(WhisperSelectionFeature.Action)
        case tts(TTSSelectionFeature.Action)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.stt, action: \.stt) {
            WhisperSelectionFeature()
        }
        Scope(state: \.tts, action: \.tts) {
            TTSSelectionFeature()
        }
    }
}
