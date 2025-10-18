//
//  RuntimeEvent.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

enum RuntimeEvent: Equatable, Sendable {
    case progress(instanceId: UUID, isActive: Bool)
    case error(instanceId: UUID, message: String)
    case ttsLanguagesListed(instanceId: UUID, languages: [String])
    case ttsVoicesListed(instanceId: UUID, voices: [TTSVoice])
    case ttsLanguageSelected(instanceId: UUID, languageCode: String?)
    case ttsVoiceSelected(instanceId: UUID, voiceId: String?)
    case ttsSelectionValidated(instanceId: UUID, isValid: Bool)
}
