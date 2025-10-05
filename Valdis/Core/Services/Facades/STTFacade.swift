//
//  STTFacade.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

/// Facade/Router for LLM operations used by view-models.
/// Centralizes provider construction, lightweight caching and error normalization.
protocol STTFacadeType: Sendable {
    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String)
    func loadModelSupport() async -> STTModelSupport
    func download(
        variant: String,
        useBackgroundSession: Bool,
        onProgress: @MainActor @escaping @Sendable (Progress) -> Void
    ) async throws -> URL
}

/// Thread-safe facade with tiny in-memory cache (to avoid spamming list endpoints during UI updates).
actor STTFacade: STTFacadeType {
    let provider: STTProvider

    init(kind: ProviderKind, baseURL: String, keychainRef: String = "", credentials: String = "") {
        if credentials.isEmpty {
            self.provider = try! ProviderFactory.makeSTT(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
        } else {
            self.provider = try! ProviderFactory.makeSTT(kind: kind, baseURL: baseURL, credentials: credentials)
        }
    }

    func loadModelSupport() async -> STTModelSupport {
        await provider.loadModelSupport()
    }
    
    func download(
        variant: String,
        useBackgroundSession: Bool,
        onProgress: @escaping @MainActor @Sendable (Progress) -> Void
    ) async throws -> URL {
        try await provider.download(variant: variant, useBackgroundSession: useBackgroundSession, onProgress: onProgress)
    }
}
