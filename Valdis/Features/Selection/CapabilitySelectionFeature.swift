//
//  CapabilitySelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import ComposableArchitecture

struct CapabilitySelectionFeature: Reducer {
    struct State: Equatable {
        var llm = LLMSelectionFeature.State()
        var stt = WhisperSelectionFeature.State()
        var tts = TTSSelectionFeature.State()
    }

    @CasePathable
    enum Action: Equatable {
        case llm(LLMSelectionFeature.Action)
        case stt(WhisperSelectionFeature.Action)
        case tts(TTSSelectionFeature.Action)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.llm, action: \.llm) {
            LLMSelectionFeature()
        }
        Scope(state: \.stt, action: \.stt) {
            WhisperSelectionFeature()
        }
        Scope(state: \.tts, action: \.tts) {
            TTSSelectionFeature()
        }
    }
}
