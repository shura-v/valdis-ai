//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


enum SetupStep: Int, CaseIterable, Hashable {
    case welcome, provider, model, stt, tts
}

#if os(iOS)
var SetupStepFooterHeight: Double = 160
#else
var SetupStepFooterHeight: Double = 132
#endif
