//
//  STTConfig.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import SwiftData
import Foundation

@Model
final class STTConfig {
    var id: UUID = UUID()

    var kindRaw: String = STTKind.whisper.rawValue
    var kind: STTKind {
        get { STTKind(rawValue: kindRaw) ?? .whisper }
        set { kindRaw = newValue.rawValue }
    }

    var modelName: String = ""
    var language: String = "auto"
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    init(
        kind: STTKind = .whisper,
        modelName: String = "",
        language: String = "auto",
    ) {
        self.kind = kind
        self.modelName = modelName
        self.language = language
    }
}
