//
//  GraphIntent.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

enum GraphIntent: Equatable, Sendable {
    case stt(STTGraphIntent)
    case tts(TTSGraphIntent)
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
