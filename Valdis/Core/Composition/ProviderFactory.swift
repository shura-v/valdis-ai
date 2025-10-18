//
//  ProviderFactory.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


import Foundation

enum ProviderFactoryError: Error {
    case unsupportedKindForCapability(kind: ProviderKind, capability: Capability)
}

struct ProviderFactory {
    static func makeLLM(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = ""
    ) throws -> LLMProvider {
        switch kind {
        case .ollama:
            return try OllamaProvider(
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        case .serverBacked:
            let provider = try OllamaProvider(
                baseURL: baseURL,
                keychainRef: keychainRef
            )
            return ServerBackedProvider(wrapping: provider)
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .llm)
        }
    }

    static func makeLLM(
        kind: ProviderKind,
        baseURL: String = "",
        credentials: String
    ) throws -> LLMProvider {
        switch kind {
        case .ollama:
            return try OllamaProvider(
                baseURL: baseURL,
                credentials: credentials
            )
        case .serverBacked:
            let provider = try OllamaProvider(
                baseURL: baseURL,
                credentials: credentials
            )
            return ServerBackedProvider(wrapping: provider)
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .llm)
        }
    }
    
    static func makeSTT(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = ""
    ) throws -> STTProvider {
        switch kind {
        case .whisper:
            return WhisperProvider()
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .stt)
        }
    }

    static func makeSTT(
        kind: ProviderKind,
        baseURL: String = "",
        credentials: String
    ) throws -> STTProvider {
        switch kind {
        case .whisper:
            return WhisperProvider()
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .stt)
        }
    }

    static func makeTTS(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = ""
    ) throws -> TTSProvider {
        switch kind {
        case .apple:
            return AppleTTSProvider()
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .tts)
        }
    }

    static func makeTTS(
        kind: ProviderKind,
        baseURL: String = "",
        credentials: String
    ) throws -> TTSProvider {
        switch kind {
        case .apple:
            return AppleTTSProvider()
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .tts)
        }
    }
}
