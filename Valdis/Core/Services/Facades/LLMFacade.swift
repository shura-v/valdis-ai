//
//  LLMFacade.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

/// Facade/Router for LLM operations used by view-models.
/// Centralizes provider construction, lightweight caching and error normalization.
protocol LLMFacadeType: Sendable {
    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String)
    func listModels() async throws -> [String]
    func probeConnection() async throws
    func canConnect() async -> Bool
}

/// Thread-safe facade with tiny in-memory cache (to avoid spamming list endpoints during UI updates).
actor LLMFacade: LLMFacadeType {
    let provider: LLMProvider

    init(kind: ProviderKind, baseURL: String, keychainRef: String = "", credentials: String = "") {
        if credentials.isEmpty {
            self.provider = try! ProviderFactory.makeLLM(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
        } else {
            self.provider = try! ProviderFactory.makeLLM(kind: kind, baseURL: baseURL, credentials: credentials)
        }
    }

    func listModels() async throws -> [String] {
        let names = try await provider.listModels()
        return names
    }

    func probeConnection() async throws {
        try await provider.probeConnection()
    }

    func canConnect() async -> Bool {
        do {
            try await probeConnection()
            return true
        } catch { return false }
    }
}
