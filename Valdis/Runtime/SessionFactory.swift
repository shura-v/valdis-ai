//
//  SessionFactory.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-01.
//

import Foundation
import Logging

enum SessionFactoryError: LocalizedError {
    case unsupportedCapability(String)
    case missingSelection(Capability)
    case providerUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedCapability(let typeName):
            return "Unsupported capability type: \(typeName)"
        case .missingSelection(let capability):
            return "No active selection for capability \(capability.rawValue)"
        case .providerUnavailable(let message):
            return message
        }
    }
}

struct ProviderSessionContext: Sendable {
    let capability: Capability
    let providerKind: ProviderKind
    let baseURL: String
    let keychainRef: String
    let instanceId: UUID?
    let selection: RoleSelectionRecord?
}

actor ProviderSession<Provider> {
    let context: ProviderSessionContext
    fileprivate let provider: Provider

    init(context: ProviderSessionContext, provider: Provider) {
        self.context = context
        self.provider = provider
    }
}

extension ProviderSession where Provider == any LLMProvider {
    func listModels() async throws -> [String] {
        try await provider.listModels()
    }

    func probeConnection() async throws {
        try await provider.probeConnection()
    }
}

extension ProviderSession where Provider == any TTSProvider {
    func listVoices() async throws -> [TTSVoice] {
        try await provider.listVoices()
    }

    func probeConnection() async throws {
        try await provider.probeConnection()
    }
}

extension ProviderSession where Provider == any STTProvider {
    func loadModelSupport() async -> STTModelSupport {
        await provider.loadModelSupport()
    }

    func download(
        variant: String,
        useBackgroundSession: Bool,
        onProgress: @MainActor @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await provider.download(
            variant: variant,
            useBackgroundSession: useBackgroundSession,
            onProgress: onProgress
        )
    }
}

actor SessionFactory {
    private let deps: AppDependencies
    private let logger = Logger(label: "Valdis.SessionFactory")

    init(deps: AppDependencies) {
        self.deps = deps
    }

    func get<T>(_ capability: T.Type) async -> ProviderSession<T>? {
        guard let capabilityKind = capability(for: capability) else {
            logger.error(
                "Unsupported capability request",
                metadata: ["type": .string(String(describing: capability))]
            )
            return nil
        }

        guard let selection = await deps.roleSelection.snapshot(capability: capabilityKind) else {
            logger.warning(
                "No active selection when resolving session",
                metadata: ["capability": .string(capabilityKind.rawValue)]
            )
            return nil
        }

        guard let instance = await deps.providerInstances.snapshot(id: selection.instanceId) else {
            logger.error(
                "Provider instance missing for selection",
                metadata: [
                    "capability": .string(capabilityKind.rawValue),
                    "instanceId": .stringConvertible(selection.instanceId)
                ]
            )
            return nil
        }

        guard let provider: T = instantiate(
            capability: capabilityKind,
            kind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            credentials: ""
        ) else {
            return nil
        }

        let context = ProviderSessionContext(
            capability: capabilityKind,
            providerKind: instance.providerKind,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            instanceId: instance.id,
            selection: selection
        )
        return ProviderSession(context: context, provider: provider)
    }

    func get<T>(
        _ capability: T.Type,
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String = ""
    ) async -> ProviderSession<T>? {
        guard let capabilityKind = capability(for: capability) else {
            logger.error(
                "Unsupported override capability request",
                metadata: ["type": .string(String(describing: capability))]
            )
            return nil
        }

        guard let provider: T = instantiate(
            capability: capabilityKind,
            kind: kind,
            baseURL: baseURL,
            keychainRef: keychainRef,
            credentials: credentials
        ) else {
            return nil
        }

        let context = ProviderSessionContext(
            capability: capabilityKind,
            providerKind: kind,
            baseURL: baseURL,
            keychainRef: keychainRef,
            instanceId: nil,
            selection: nil
        )
        return ProviderSession(context: context, provider: provider)
    }

    private func instantiate<T>(
        capability: Capability,
        kind: ProviderKind,
        baseURL: String,
        keychainRef: String,
        credentials: String
    ) -> T? {
        do {
            switch capability {
            case .llm:
                guard let provider = try buildLLM(
                    kind: kind,
                    baseURL: baseURL,
                    keychainRef: keychainRef,
                    credentials: credentials
                ) as? T else {
                    logger.error(
                        "Resolved LLM provider does not match requested type",
                        metadata: ["type": .string(String(describing: T.self))]
                    )
                    return nil
                }
                return provider

            case .stt:
                guard let provider = try buildSTT(
                    kind: kind,
                    baseURL: baseURL,
                    keychainRef: keychainRef,
                    credentials: credentials
                ) as? T else {
                    logger.error(
                        "Resolved STT provider does not match requested type",
                        metadata: ["type": .string(String(describing: T.self))]
                    )
                    return nil
                }
                return provider

            case .tts:
                guard let provider = try buildTTS(
                    kind: kind,
                    baseURL: baseURL,
                    keychainRef: keychainRef,
                    credentials: credentials
                ) as? T else {
                    logger.error(
                        "Resolved TTS provider does not match requested type",
                        metadata: ["type": .string(String(describing: T.self))]
                    )
                    return nil
                }
                return provider
            }
        } catch {
            logger.error(
                "Failed to instantiate provider",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "kind": .string(kind.rawValue),
                    "baseURL": .string(baseURL),
                    "error": .string(error.localizedDescription)
                ]
            )
            return nil
        }
    }

    private func buildLLM(
        kind: ProviderKind,
        baseURL: String,
        keychainRef: String,
        credentials: String
    ) throws -> any LLMProvider {
        if credentials.isEmpty {
            return try deps.makeLLMProvider(
                kind: kind,
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        } else {
            return try deps.makeLLMProvider(
                kind: kind,
                baseURL: baseURL,
                credentials: credentials
            )
        }
    }

    private func buildSTT(
        kind: ProviderKind,
        baseURL: String,
        keychainRef: String,
        credentials: String
    ) throws -> any STTProvider {
        if credentials.isEmpty {
            return deps.makeSTTProvider(
                kind: kind,
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        } else {
            return deps.makeSTTProvider(
                kind: kind,
                baseURL: baseURL,
                credentials: credentials
            )
        }
    }

    private func buildTTS(
        kind: ProviderKind,
        baseURL: String,
        keychainRef: String,
        credentials: String
    ) throws -> any TTSProvider {
        if credentials.isEmpty {
            return deps.makeTTSProvider(
                kind: kind,
                baseURL: baseURL,
                keychainRef: keychainRef
            )
        } else {
            return deps.makeTTSProvider(
                kind: kind,
                baseURL: baseURL,
                credentials: credentials
            )
        }
    }

    private func capability(for type: Any.Type) -> Capability? {
        if type == (any LLMProvider).self {
            return .llm
        }
        if type == (any STTProvider).self {
            return .stt
        }
        if type == (any TTSProvider).self {
            return .tts
        }
        return nil
    }
}
