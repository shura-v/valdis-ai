//
//  STTRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import SwiftData
import Foundation

protocol STTRepository {
    func getOrCreate() throws -> STTConfig
    func update(language: String) throws -> STTConfig
}

final class DefaultSTTRepository: STTRepository {
    private let context: ModelContext
    private let defaultModelName = "defaultModel"

    init(context: ModelContext) {
        self.context = context
    }

    func getOrCreate() throws -> STTConfig {
        let descriptor = FetchDescriptor<STTConfig>()
        let found = try context.fetch(descriptor)
        if let found = found.first {
            return found
        }
        
        let newConfig = STTConfig(
            kind: .whisper,
            modelName: nil,   // WhisperKit автоматически выбирает модель под текущий девайс
            language: "auto",
            createdAt: .now,
            updatedAt: .now
        )
        context.insert(newConfig)
        try context.save()
        return newConfig
    }

    @discardableResult
    func update(language: String) throws -> STTConfig {
        let cfg = try getOrCreate()
        cfg.language = language
        cfg.updatedAt = .now
        try context.save()
        return cfg
    }
}
