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
    var singletonKey: String = "singleton"
    
    var id: UUID = UUID()
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    var currentLLMKind: LLMProviderKind = LLMProviderKind.ollama
    var currentSTTKind: STTKind = STTKind.whisper
    var currentTTSKind: TTSKind = TTSKind.apple

    init() {
    }
}
