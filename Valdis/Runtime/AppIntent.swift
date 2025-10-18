//
//  AppIntent.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-09.
//

import Foundation

enum AppIntent: Equatable, Sendable {
    case ttsListVoices(providerId: UUID, forceRefresh: Bool)
    case ttsSelectLanguage(providerId: UUID, language: String?)
    case ttsSelectVoice(providerId: UUID, voiceId: String?)
    case ttsValidateSelection(providerId: UUID?)
}
