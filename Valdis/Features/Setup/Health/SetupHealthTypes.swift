//
//  SetupHealth.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import Foundation

public enum SetupHealthStatus: Equatable, Sendable {
    case pending
    case checking
    case ok
    case error(String)
}

enum SetupHealthCheckKind: Hashable, Sendable, CaseIterable {
    case llm
    case stt
    case tts
}

extension SetupHealthCheckKind {
    var capability: Capability {
        switch self {
        case .llm: return .llm
        case .stt: return .stt
        case .tts: return .tts
        }
    }

    init(capability: Capability) {
        switch capability {
        case .llm: self = .llm
        case .stt: self = .stt
        case .tts: self = .tts
        }
    }

    var resourceDescription: String {
        switch self {
        case .llm:
            return "Model"
        case .stt:
            return "Transcription model"
        case .tts:
            return "Voice"
        }
    }

    func requiresResource(provider: ProviderSnapshot?) -> Bool {
        switch self {
        case .llm:
            guard let provider else { return true }
            return provider.kind != .serverBacked
        case .stt, .tts:
            return true
        }
    }

    func resourceIssue(
        selection: RoleSelectionRecord?,
        inventory: [CapabilityInventoryItem],
        requiresResource: Bool,
        resourceDescription: String
    ) -> String? {
        guard requiresResource else { return nil }

        switch self {
        case .llm, .stt:
            let resourceID = selection?.resourceID.nonEmpty
            return Self.genericResourceIssue(
                requiresResource: requiresResource,
                resourceID: resourceID,
                inventory: inventory,
                description: resourceDescription
            )

        case .tts:
            guard let language = selection?.resourceID.nonEmpty else {
                return "Language not selected"
            }
            guard
                let params = TTSParams.from(data: selection?.paramsJSON),
                let voiceID = params.voiceID?.nonEmpty
            else {
                return "Voice not selected"
            }
            if inventory.isEmpty == false,
               inventory.contains(where: { $0.id == voiceID }) == false {
                return "Voice unavailable"
            }
            _ = language // currently used only to ensure language is present
            return nil
        }
    }

    private static func genericResourceIssue(
        requiresResource: Bool,
        resourceID: String?,
        inventory: [CapabilityInventoryItem],
        description: String
    ) -> String? {
        guard requiresResource else { return nil }
        guard let resourceID, resourceID.isEmpty == false else {
            return "\(description) not selected"
        }
        if inventory.isEmpty == false,
           inventory.contains(where: { $0.id == resourceID }) == false {
            return "\(description) unavailable"
        }
        return nil
    }
}
