//
//  GraphIntent.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-09.
//

import Foundation

enum GraphIntent: Equatable, Sendable {
    case ttsListVoices(providerId: UUID, forceRefresh: Bool)
    case ttsSelectLanguage(providerId: UUID, language: String?)
    case ttsSelectVoice(providerId: UUID, voiceId: String?)
    case ttsValidateSelection(providerId: UUID?)
}

extension GraphIntent {
    init(from intent: AppIntent) {
        switch intent {
        case let .ttsListVoices(providerId, forceRefresh):
            self = .ttsListVoices(providerId: providerId, forceRefresh: forceRefresh)
        case let .ttsSelectLanguage(providerId, language):
            self = .ttsSelectLanguage(providerId: providerId, language: language)
        case let .ttsSelectVoice(providerId, voiceId):
            self = .ttsSelectVoice(providerId: providerId, voiceId: voiceId)
        case let .ttsValidateSelection(providerId):
            self = .ttsValidateSelection(providerId: providerId)
        }
    }
}
