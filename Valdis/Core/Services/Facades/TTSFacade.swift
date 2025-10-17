//
//  TTSFacadeType.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import Foundation


protocol TTSFacadeType: Sendable {
    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String)
    @MainActor
    func listVoices() async throws -> [TTSVoice]
    @MainActor
    func probeConnection() async throws
    @MainActor
    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback
}

final class TTSFacade: TTSFacadeType {
    let provider: TTSProvider

    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String) {
        if credentials.isEmpty {
            provider = try! ProviderFactory.makeTTS(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
        } else {
            provider = try! ProviderFactory.makeTTS(kind: kind, baseURL: baseURL, credentials: credentials)
        }
    }

    @MainActor
    func listVoices() async throws -> [TTSVoice] {
        try await provider.listVoices()
    }

    @MainActor
    func probeConnection() async throws {
        try await provider.probeConnection()
    }

    @MainActor
    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback {
        try provider.speak(text, params: params)
    }
}
