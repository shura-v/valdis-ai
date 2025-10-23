//
//  TTSProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

public struct TTSVoice: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var language: String
}

public struct TTSSpeakParams: Codable, Sendable {
    public var voiceID: String? = nil
    public var rate: Float? = nil      // 0.0...1.0 (будет нормализовано)
    public var pitch: Float? = nil     // ~0.5...2.0 (будет нормализовано)
    public var volume: Float? = nil    // 0.0...1.0 (будет нормализовано)
}

@MainActor
public protocol TTSPlayback {
    var isSpeaking: Bool { get }
    func stop()
}

protocol TTSProvider: Sendable {
    @MainActor
    func listVoices() async throws -> [TTSVoice]
    @MainActor
    func probeConnection() async throws
    @MainActor
    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback
}
