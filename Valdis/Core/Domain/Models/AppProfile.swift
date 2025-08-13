//
//  AppProfile.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import SwiftData
import Foundation

@Model
final class AppProfile {
    var id: UUID = UUID()
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    var currentLLMKind: LLMKind = LLMKind.ollama
    var currentLLMConfigId: UUID = UUID()

    var currentSTTKind: STTKind = STTKind.whisper
    var currentSTTConfigId: UUID = UUID()

    var currentTTSKind: TTSKind = TTSKind.apple
    var currentTTSConfigId: UUID = UUID()

    init(
        currentLLMConfigId: UUID,
        currentSTTConfigId: UUID,
        currentTTSConfigId: UUID,
    ) {
        self.currentLLMConfigId = currentLLMConfigId
        self.currentSTTConfigId = currentSTTConfigId
        self.currentTTSConfigId = currentTTSConfigId
    }
}
