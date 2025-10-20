//
//  GraphIntent.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

enum GraphIntent: Equatable, Sendable {
    case initEnvironment(InitEnvironmentGraphIntent)
    case llm(LLMGraphIntent)
    case stt(STTGraphIntent)
    case tts(TTSGraphIntent)
    case server(ServerGraphIntent)
}

enum InitEnvironmentGraphIntent: Equatable, Sendable {
    case bootstrapSelections
}

enum LLMGraphIntent: Equatable, Sendable {
    case listModels(LLMListModelsIntent)
    case selectModel(LLMSelectModelIntent)
    case probeProvider(LLMProbeProviderIntent)
    case configureProvider(LLMConfigureProviderIntent)
    case configureServerBacked(LLMConfigureServerBackedIntent)
}

enum TTSGraphIntent: Equatable, Sendable {
    case listVoices(TTSListVoicesIntent)
    case selectLanguage(TTSSelectLanguageIntent)
    case selectVoice(TTSSelectVoiceIntent)
    case applySelection(TTSApplySelectionIntent)
    case validateSelection(TTSValidateSelectionIntent)
}

enum STTGraphIntent: Equatable, Sendable {
    case loadModelSupport(STTLoadModelSupportIntent)
    case applySelection(STTApplySelectionIntent)
    case validateSelection(STTValidateSelectionIntent)
    case downloadModel(STTDownloadModelIntent)
    case deleteModel(STTDeleteModelIntent)
}
