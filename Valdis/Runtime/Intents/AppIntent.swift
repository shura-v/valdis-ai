//
//  AppIntent.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

enum AppIntent: Equatable, Sendable {
    case initEnvironment(InitEnvironmentAppIntent)
    case llm(LLMAppIntent)
    case stt(STTAppIntent)
    case tts(TTSAppIntent)
    case server(ServerAppIntent)
}

enum InitEnvironmentAppIntent: Equatable, Sendable {
    case bootstrapSelections
}

enum LLMAppIntent: Equatable, Sendable {
    case listModels(LLMListModelsIntent)
    case selectModel(LLMSelectModelIntent)
    case probeProvider(LLMProbeProviderIntent)
    case configureProvider(LLMConfigureProviderIntent)
    case configureServerBacked(LLMConfigureServerBackedIntent)
}

enum TTSAppIntent: Equatable, Sendable {
    case listVoices(TTSListVoicesIntent)
    case selectLanguage(TTSSelectLanguageIntent)
    case selectVoice(TTSSelectVoiceIntent)
    case applySelection(TTSApplySelectionIntent)
    case validateSelection(TTSValidateSelectionIntent)
}

enum STTAppIntent: Equatable, Sendable {
    case loadModelSupport(STTLoadModelSupportIntent)
    case applySelection(STTApplySelectionIntent)
    case validateSelection(STTValidateSelectionIntent)
    case downloadModel(STTDownloadModelIntent)
    case deleteModel(STTDeleteModelIntent)
}

struct TTSListVoicesIntent: Equatable, Sendable {
    var instanceId: UUID
    var provider: ProviderDescriptor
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
    var voiceID: String?
}

struct TTSApplySelectionIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var languageCode: String?
    var voiceID: String?
}

struct TTSValidateSelectionIntent: Equatable, Sendable {
    var instanceId: UUID
    var languageCode: String?
    var voiceID: String?
}

struct LLMListModelsIntent: Equatable, Sendable {
    var instanceId: UUID
    var provider: ProviderDescriptor
    var forceRefresh: Bool
}

struct LLMSelectModelIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var modelId: String
}

struct LLMProbeProviderIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var baseURL: String
    var keychainRef: String
}

struct LLMConfigureProviderIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var baseURL: String
    var keychainRef: String
    /// `nil` → keep existing secret, `""` → clear, other values → replace with provided token.
    var secret: String?
}

struct LLMConfigureServerBackedIntent: Equatable, Sendable {
    var instanceId: UUID
    var baseURL: String
    var port: Int?
}

struct STTLoadModelSupportIntent: Equatable, Sendable {
    var instanceId: UUID
    var provider: ProviderDescriptor
}

struct STTApplySelectionIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var modelId: String?
}

struct STTValidateSelectionIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var modelId: String?
}

struct STTDownloadModelIntent: Equatable, Sendable {
    var instanceId: UUID
    var provider: ProviderDescriptor
    var modelId: String
}

struct STTDeleteModelIntent: Equatable, Sendable {
    var instanceId: UUID
    var providerKind: ProviderKind
    var modelId: String
}
