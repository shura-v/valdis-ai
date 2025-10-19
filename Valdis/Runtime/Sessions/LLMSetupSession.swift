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
    private enum CredentialSource: Sendable {
        case keychain(String)
        case inline(String)
        case none
    }

    private let factory: SessionFactory
    private let logger = Logger(label: "Valdis.LLMSetupSession")

    init(factory: SessionFactory) {
        self.factory = factory
    }

    func listModels(descriptor: LLMProviderDescriptor) async throws -> [String] {
        let session = try await resolveSession(
            descriptor: descriptor,
            credentials: .keychain(descriptor.keychainRef)
        )
        return try await session.listModels()
    }

    func probeConnection(
        descriptor: LLMProviderDescriptor,
        secretOverride: String?
    ) async throws {
        let source = credentialSource(secret: secretOverride, keychainRef: descriptor.keychainRef)
        let session = try await resolveSession(
            descriptor: descriptor,
            credentials: source
        )
        try await session.probeConnection()
    }

    private func resolveSession(
        descriptor: LLMProviderDescriptor,
        credentials: CredentialSource
    ) async throws -> ProviderSession<any LLMProvider> {
        let providerDescriptor: ProviderDescriptor
        let failureMessage: String

        switch credentials {
        case .keychain(let ref):
            providerDescriptor = ProviderDescriptor(
                kind: descriptor.kind,
                baseURL: descriptor.baseURL,
                keychainRef: ref,
                credentials: nil
            )
            failureMessage = "Unable to resolve provider for keychain reference \(ref)"

        case .none:
            providerDescriptor = ProviderDescriptor(
                kind: descriptor.kind,
                baseURL: descriptor.baseURL,
                keychainRef: "",
                credentials: nil
            )
            failureMessage = "Unable to resolve provider without credentials"

        case .inline(let secret):
            logger.debug(
                "Using inline credentials for transient provider",
                metadata: [
                    "kind": .string(descriptor.kind.rawValue),
                    "baseURL": .string(descriptor.baseURL)
                ]
            )
            providerDescriptor = ProviderDescriptor(
                kind: descriptor.kind,
                baseURL: descriptor.baseURL,
                keychainRef: "",
                credentials: secret
            )
            failureMessage = "Unable to resolve provider with inline credentials"
        }

        guard let session = await factory.get(
            LLMProvider.self,
            descriptor: providerDescriptor
        ) else {
            throw SessionFactoryError.providerUnavailable(failureMessage)
        }
        return session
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
