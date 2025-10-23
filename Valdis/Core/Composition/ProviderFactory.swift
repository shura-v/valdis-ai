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
        descriptor: ProviderDescriptor
    ) throws -> LLMProvider {
        switch descriptor.kind {
        case .ollama:
            if let credentials = descriptor.credentials, !credentials.isEmpty {
                return try OllamaProvider(
                    baseURL: descriptor.baseURL,
                    credentials: credentials,
                    authKind: descriptor.authKind
                )
            }
            return try OllamaProvider(
                baseURL: descriptor.baseURL,
                keychainRef: descriptor.keychainRef,
                authKind: descriptor.authKind
            )
        case .serverBacked:
            return ServerBackedProvider(baseURL: descriptor.baseURL)
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: descriptor.kind, capability: .llm)
        }
    }

    static func makeSTT(
        descriptor: ProviderDescriptor
    ) throws -> STTProvider {
        switch descriptor.kind {
        case .whisper:
            return WhisperProvider()
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: descriptor.kind, capability: .stt)
        }
    }

    static func makeTTS(
        descriptor: ProviderDescriptor
    ) throws -> TTSProvider {
        switch descriptor.kind {
        case .apple:
            return AppleTTSProvider()
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: descriptor.kind, capability: .tts)
        }
    }
}
