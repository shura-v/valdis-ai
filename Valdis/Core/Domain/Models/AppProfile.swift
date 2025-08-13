//
//  AppProfile.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import SwiftData
import Foundation

@Model final class AppProfile {
    @Attribute(.unique) var id: UUID
    var currentLLMConfigId: UUID?
    var currentSTTConfigId: UUID?
    var currentTTSConfigId: UUID?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        currentLLMConfigId: UUID? = nil,
        currentSTTConfigId: UUID? = nil,
        currentTTSConfigId: UUID? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.currentLLMConfigId = currentLLMConfigId
        self.currentSTTConfigId = currentSTTConfigId
        self.currentTTSConfigId = currentTTSConfigId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
