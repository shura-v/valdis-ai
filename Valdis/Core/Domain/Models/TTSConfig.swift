//
//  AudioConfig.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import SwiftData
import Foundation
import AVFoundation

@Model final class TTSConfig {
    var id: UUID = UUID()
    var kindRaw: String = TTSKind.apple.rawValue
    var kind: TTSKind {
        get { TTSKind(rawValue: kindRaw) ?? .apple }
        set { kindRaw = newValue.rawValue }
    }
    
    var language: String = ""
    var voice: String = ""
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    var pitch: Float = 1.0
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    init(
        kind: TTSKind = .apple,
        language: String,
        voice: String,
        rate: Float?,
        pitch: Float?,
    ) {
        self.kind = kind
        self.voice = voice
        self.language = language
        if let rate {self.rate = rate}
        if let pitch {self.pitch = pitch}
    }
}
