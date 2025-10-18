//
//  GraphIntent.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

enum GraphIntent: Equatable, Sendable {
    case tts(TTSGraphIntent)
}

enum TTSGraphIntent: Equatable, Sendable {
    case listVoices(TTSListVoicesIntent)
    case selectLanguage(TTSSelectLanguageIntent)
    case selectVoice(TTSSelectVoiceIntent)
    case applySelection(TTSApplySelectionIntent)
    case validateSelection(TTSValidateSelectionIntent)
}
