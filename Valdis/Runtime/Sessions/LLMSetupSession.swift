//
//  LLMSetupSession.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import Foundation
import Logging

protocol LLMSetupSessioning: Actor, Sendable {
    func listModels(descriptor: LLMProviderDescriptor) async throws -> [String]
    func probeConnection(
        descriptor: LLMProviderDescriptor,
        secretOverride: String?
    ) async throws
}

actor LLMSetupSession: LLMSetupSessioning {
    private struct CacheKey: Hashable, Sendable {
        enum Credential: Hashable, Sendable {
            case keychain(String)
            case none
        }

        var kind: ProviderKind
        var baseURL: String
        var credential: Credential
    }

    private enum CredentialSource: Sendable {
        case keychain(String)
        case inline(String)
        case none
    }

    private let deps: AppDependencies
    private let logger = Logger(label: "Valdis.LLMSetupSession")
    private var providers: [CacheKey: any LLMProvider] = [:]

    init(deps: AppDependencies) {
        self.deps = deps
    }

    func listModels(descriptor: LLMProviderDescriptor) async throws -> [String] {
        let provider = try resolveProvider(
            descriptor: descriptor,
            credentials: .keychain(descriptor.keychainRef)
        )
        return try await provider.listModels()
    }

    func probeConnection(
        descriptor: LLMProviderDescriptor,
        secretOverride: String?
    ) async throws {
        let source = credentialSource(secret: secretOverride, keychainRef: descriptor.keychainRef)
        let provider = try resolveProvider(
            descriptor: descriptor,
            credentials: source
        )
        try await provider.probeConnection()
    }

    private func resolveProvider(
        descriptor: LLMProviderDescriptor,
        credentials: CredentialSource
    ) throws -> any LLMProvider {
        switch credentials {
        case .keychain(let ref):
            let cacheKey = CacheKey(kind: descriptor.kind, baseURL: descriptor.baseURL, credential: .keychain(ref))
            if let provider = providers[cacheKey] {
                return provider
            }
            let provider = try deps.makeLLMProvider(
                kind: descriptor.kind,
                baseURL: descriptor.baseURL,
                keychainRef: ref
            )
            providers[cacheKey] = provider
            return provider

        case .none:
            let cacheKey = CacheKey(kind: descriptor.kind, baseURL: descriptor.baseURL, credential: .none)
            if let provider = providers[cacheKey] {
                return provider
            }
            let provider = try deps.makeLLMProvider(
                kind: descriptor.kind,
                baseURL: descriptor.baseURL,
                keychainRef: ""
            )
            providers[cacheKey] = provider
            return provider

        case .inline(let secret):
            logger.debug(
                "Using inline credentials for transient provider",
                metadata: [
                    "kind": .string(descriptor.kind.rawValue),
                    "baseURL": .string(descriptor.baseURL)
                ]
            )
            return try deps.makeLLMProvider(
                kind: descriptor.kind,
                baseURL: descriptor.baseURL,
                credentials: secret
            )
        }
    }

    private func credentialSource(secret: String?, keychainRef: String) -> CredentialSource {
        if let secret {
            if secret.isEmpty {
                return .none
            } else {
                return .inline(secret)
            }
        }

        if keychainRef.isEmpty {
            return .none
        }

        return .keychain(keychainRef)
    }
}
