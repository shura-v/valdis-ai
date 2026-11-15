//
//  ProviderKind.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//



enum ProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    case serverBacked
    case http
    case ollama
    case openAICompatible
    case anthropic
    case apple
    case whisper
    case ttsKit

    var label: String {
        switch self {
        case .serverBacked: return "\(AppEnvironment.shared.appName) on your Mac"
        case .http:         return "HTTP API"
        case .ollama:       return "Ollama"
        case .openAICompatible: return "OpenAI-compatible"
        case .anthropic: return "Anthropic (Claude)"
        case .apple:        return "Apple"
        case .whisper:      return "WhisperKit"
        case .ttsKit:       return "TTSKit"
        }
    }

    var defaultConnectionType: ConnectionType {
        switch self {
        case .serverBacked:
            return .serverBacked
        case .ollama:
            return .http
        case .http, .openAICompatible, .anthropic:
            return .http
        case .apple, .whisper, .ttsKit:
            return .onDevice
        }
    }

    var defaultStorageKind: StorageKind {
        switch self {
        case .serverBacked:
            return .remote
        case .ollama:
            return .providerLocal
        case .http, .openAICompatible, .anthropic:
            return .remote
        case .apple:
            return .system
        case .whisper, .ttsKit:
            return .appSupport
        }
    }
}
