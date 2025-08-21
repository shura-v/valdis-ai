//
//  TTSFacadeType.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import Foundation


@MainActor
protocol TTSFacadeType: Sendable {
    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String)
    func listVoices() async throws -> [TTSVoice]
    func probeConnection() async throws
    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback
}

@MainActor final class TTSFacade: TTSFacadeType {
    let provider: TTSProvider

    init(kind: ProviderKind, baseURL: String, keychainRef: String, credentials: String) {
        if credentials.isEmpty {
            self.provider = try! ProviderFactory.makeTTS(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
        } else {
            self.provider = try! ProviderFactory.makeTTS(kind: kind, baseURL: baseURL, credentials: credentials)
        }
    }

    func listVoices() async throws -> [TTSVoice] {
        try await provider.listVoices()
    }

    func probeConnection() async throws {
        try await provider.probeConnection()
    }

    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback {
        try provider.speak(text, params: params)
    }
}
