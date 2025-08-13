//
//  STTRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import SwiftData
import Foundation

protocol STTRepository {
    func getOrCreate(kind: STTKind) throws -> STTConfig
    func current(kind: STTKind) throws -> STTConfig?
    @discardableResult func update(kind: STTKind, modelName: String?, language: String?) throws -> STTConfig
}

final class DefaultSTTRepository: STTRepository {
    private let context: ModelContext
    private let defaultModelName = "defaultModel"

    init(context: ModelContext) {
        self.context = context
    }

    func getOrCreate(kind: STTKind) throws -> STTConfig {
        var descriptor = FetchDescriptor<STTConfig>(
            predicate: #Predicate { $0.kindRaw == kind.rawValue }
        )
        descriptor.fetchLimit = 1
        let found = try context.fetch(descriptor)
        if let found = found.first {
            return found
        }
        
        let newConfig = STTConfig(
            kind: .whisper,
            modelName: "",   // WhisperKit автоматически выбирает модель под текущий девайс
            language: "auto",
        )
        context.insert(newConfig)
        try context.save()
        return newConfig
    }

    func current(kind: STTKind) throws -> STTConfig? {
        var descriptor = FetchDescriptor<STTConfig>(predicate: #Predicate { $0.kind == kind })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
    
    @discardableResult
    func update(kind: STTKind, modelName: String?, language: String?) throws -> STTConfig {
        let cfg = try getOrCreate(kind: kind)
        if let modelName { cfg.modelName = modelName }
        if let language { cfg.language = language }
        cfg.updatedAt = .now
        try context.save()
        return cfg
    }
}
