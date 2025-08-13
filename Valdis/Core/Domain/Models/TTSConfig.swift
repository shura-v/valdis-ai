//
//  AudioConfig.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import SwiftData
import Foundation

@Model final class TTSConfig {
    @Attribute(.unique) var id: UUID
    var kind: TTSKind
    var language: String
    var voice: String // AVSpeechSynthesisVoice.speechVoices().first?.identifier
    var rate: Double
    var pitch: Double
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        kind: TTSKind = .apple,
        language: String,
        voice: String,
        rate: Double = 0.5,
        pitch: Double = 1.0,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.kind = kind
        self.language = language
        self.voice = voice
        self.rate = rate
        self.pitch = pitch
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
