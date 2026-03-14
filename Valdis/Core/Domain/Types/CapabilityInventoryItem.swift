//
//  CapabilityInventoryItem.swift
//  Valdis
//
//

import Foundation

struct CapabilityInventoryItem: Equatable, Sendable, Identifiable {
    enum Payload: Equatable, Sendable {
        case llmModel(LLMModelMetadata)
        case ttsVoice(TTSVoice)
        case sttModel(STTModelMetadata)
    }

    var id: String
    var capability: Capability
    var displayName: String
    var payload: Payload

    init(
        capability: Capability,
        id: String,
        displayName: String? = nil,
        payload: Payload
    ) {
        self.capability = capability
        self.id = id
        self.displayName = displayName ?? id
        self.payload = payload
    }
}

extension CapabilityInventoryItem {
    static func llmModel(
        id: String,
        displayName: String? = nil,
        metadata: LLMModelMetadata = .unknown
    ) -> CapabilityInventoryItem {
        CapabilityInventoryItem(
            capability: .llm,
            id: id,
            displayName: displayName,
            payload: .llmModel(metadata)
        )
    }

    static func ttsVoice(_ voice: TTSVoice) -> CapabilityInventoryItem {
        CapabilityInventoryItem(
            capability: .tts,
            id: voice.id,
            displayName: voice.name,
            payload: .ttsVoice(voice)
        )
    }

    static func sttModel(id: String, displayName: String? = nil, isDefault: Bool) -> CapabilityInventoryItem {
        CapabilityInventoryItem(
            capability: .stt,
            id: id,
            displayName: displayName ?? id,
            payload: .sttModel(.init(isDefault: isDefault))
        )
    }

    var voice: TTSVoice? {
        guard case let .ttsVoice(voice) = payload else { return nil }
        return voice
    }

    var llmModelMetadata: LLMModelMetadata? {
        guard case let .llmModel(metadata) = payload else { return nil }
        return metadata
    }

    var sttModelMetadata: STTModelMetadata? {
        guard case let .sttModel(metadata) = payload else { return nil }
        return metadata
    }

    static func voiceGender(
        forVoiceID voiceID: String?,
        in inventory: [CapabilityInventoryItem]
    ) -> TTSVoiceGender? {
        guard let voiceID, voiceID.isEmpty == false else { return nil }
        guard let voice = inventory.compactMap(\.voice).first(where: { $0.id == voiceID }) else { return nil }
        return voice.gender
    }
}

struct STTModelMetadata: Equatable, Sendable {
    var isDefault: Bool
}

struct LLMModelMetadata: Equatable, Sendable {
    var supportedInputs: LlmModelSupportedInputs
    var supportedLanguages: [String]?

    init(
        supportedInputs: LlmModelSupportedInputs = .unknown,
        supportedLanguages: [String]? = nil
    ) {
        self.supportedInputs = supportedInputs
        self.supportedLanguages = supportedLanguages
    }
}

extension LLMModelMetadata {
    static let unknown = Self(supportedInputs: .unknown, supportedLanguages: nil)
}
