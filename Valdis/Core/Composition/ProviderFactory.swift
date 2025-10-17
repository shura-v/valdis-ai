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
        keychainRef: String = "",
        conversationRepo: (any ConversationRepository)? = nil,
        messageRepo: (any MessageRepository)? = nil,
        inferenceStore: InferenceContextStore? = nil,
        graphRunner: (any GraphRunning)? = nil,
        uuidGenerator: UUIDGenerator = .live,
        dateProvider: DateProvider = .live,
        eventEmitter: (any RealtimeEventEmitting)? = nil
    ) throws -> LLMProvider {
        switch kind {
        case .ollama:
            return try OllamaProvider(
                baseURL: baseURL,
                keychainRef: keychainRef,
                conversationRepo: conversationRepo,
                messageRepo: messageRepo,
                inferenceStore: inferenceStore,
                graphRunner: graphRunner,
                uuidGenerator: uuidGenerator,
                dateProvider: dateProvider,
                eventEmitter: eventEmitter
            )
        default:
            throw ProviderFactoryError.unsupportedKindForCapability(kind: kind, capability: .llm)
        }
    }

    static func makeLLM(
        kind: ProviderKind,
        baseURL: String = "",
        credentials: String,
        conversationRepo: (any ConversationRepository)? = nil,
        messageRepo: (any MessageRepository)? = nil,
        inferenceStore: InferenceContextStore? = nil,
        graphRunner: (any GraphRunning)? = nil,
        uuidGenerator: UUIDGenerator = .live,
        dateProvider: DateProvider = .live,
        eventEmitter: (any RealtimeEventEmitting)? = nil
    ) throws -> LLMProvider {
        switch kind {
        case .ollama:
            return try OllamaProvider(
                baseURL: baseURL,
                credentials: credentials,
                conversationRepo: conversationRepo,
                messageRepo: messageRepo,
                inferenceStore: inferenceStore,
                graphRunner: graphRunner,
                uuidGenerator: uuidGenerator,
                dateProvider: dateProvider,
                eventEmitter: eventEmitter
            )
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

    @MainActor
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

    @MainActor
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
