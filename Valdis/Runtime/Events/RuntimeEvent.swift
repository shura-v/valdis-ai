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
    case llmModelsListed(instanceId: UUID, models: [String])
    case llmModelSelected(instanceId: UUID, modelId: String?)
    case llmProviderReady(instanceId: UUID, baseURL: String, keychainRef: String, hasStoredSecret: Bool)
    case llmServerBackedConfigured(instanceId: UUID, baseURL: String)
    case ttsLanguagesListed(instanceId: UUID, languages: [String])
    case ttsVoicesListed(instanceId: UUID, voices: [TTSVoice])
    case ttsLanguageSelected(instanceId: UUID, languageCode: String?)
    case ttsVoiceSelected(instanceId: UUID, voiceId: String?)
    case ttsSelectionValidated(instanceId: UUID, isValid: Bool)
    case sttModelSupportLoaded(instanceId: UUID, support: STTModelSupport)
    case sttSelectionValidated(instanceId: UUID, installedSize: Int64, isValid: Bool)
    case sttDownloadStarted(instanceId: UUID)
    case sttDownloadProgress(instanceId: UUID, fraction: Double)
    case sttDownloadFinished(instanceId: UUID, installedSize: Int64)
    case sttDownloadCancelled(instanceId: UUID)
    case sttModelDeleted(instanceId: UUID)
    case realtimeServerStatus(instanceId: UUID, status: RealtimeServerWorkflowStatus)
}
