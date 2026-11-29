//
//  ProviderKind.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//



enum ProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    case serverBacked
    case http
    case apple
    case whisper
    case ttsKit

    var label: String {
        switch self {
        case .serverBacked: return "\(AppEnvironment.shared.appName) on your Mac"
        case .http:         return "HTTP API"
        case .apple:        return "Apple"
        case .whisper:      return "WhisperKit"
        case .ttsKit:       return "TTSKit"
        }
    }

    var defaultConnectionType: ConnectionType {
        switch self {
        case .serverBacked:
            return .serverBacked
        case .http:
            return .http
        case .apple, .whisper, .ttsKit:
            return .onDevice
        }
    }

    var defaultStorageKind: StorageKind {
        switch self {
        case .serverBacked:
            return .remote
        case .http:
            return .remote
        case .apple:
            return .system
        case .whisper, .ttsKit:
            return .appSupport
        }
    }
}
