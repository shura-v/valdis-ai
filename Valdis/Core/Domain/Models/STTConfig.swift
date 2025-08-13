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
    @Attribute(.unique)
    var id: UUID

    var kind: STTKind
    var modelName: String?
    var language: String?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        kind: STTKind = .whisper,
        modelName: String? = nil,
        language: String = "auto",
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.kind = kind
        self.modelName = modelName
        self.language = language
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
