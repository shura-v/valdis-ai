//
//  AppIntent.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

enum AppIntent: Equatable, Sendable {
    case tts(TTSAppIntent)
}

enum TTSAppIntent: Equatable, Sendable {
    case listVoices(TTSListVoicesIntent)
    case selectLanguage(TTSSelectLanguageIntent)
    case selectVoice(TTSSelectVoiceIntent)
    case applySelection(TTSApplySelectionIntent)
    case validateSelection(TTSValidateSelectionIntent)
}

struct TTSListVoicesIntent: Equatable, Sendable {
    var instanceId: UUID
    var provider: TTSProviderDescriptor
    var forceRefresh: Bool
}

struct TTSSelectLanguageIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var languageCode: String?
}

struct TTSSelectVoiceIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var voiceId: String?
}

struct TTSApplySelectionIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var languageCode: String?
    var voiceId: String?
}

struct TTSValidateSelectionIntent: Equatable, Sendable {
    var instanceId: UUID
    var languageCode: String?
    var voiceId: String?
}
