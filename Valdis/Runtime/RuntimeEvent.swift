//
//  RuntimeEvent.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-09.
//

import Foundation

struct RuntimeError: Equatable, Sendable {
    var message: String
}

enum RuntimeEvent: Equatable, Sendable {
    case ttsLanguagesListed([String])
    case ttsVoicesListed(selectedLanguage: String?, voices: [TTSVoice])
    case ttsLanguageSelected(String?)
    case ttsVoiceSelected(String?)
    case ttsSelectionValidated(Bool)
    case completed
    case error(RuntimeError)
}
