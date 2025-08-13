//
//  TTSRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import SwiftData
import Foundation

@MainActor
protocol TTSRepository {
    func getOrCreate(kind: TTSKind) throws -> TTSConfig
    func current(kind: TTSKind) throws -> TTSConfig?
    @discardableResult func update(
        kind: TTSKind,
        language: String?,
        voice: String?,
        rate: Float?,
        pitch: Float?
    ) throws -> TTSConfig
}

@MainActor
final class DefaultTTSRepository: TTSRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func getOrCreate(kind: TTSKind) throws -> TTSConfig {
        var descriptor = FetchDescriptor<TTSConfig>(predicate: #Predicate { $0.kindRaw == kind.rawValue })
        descriptor.fetchLimit = 1
        if let found = try context.fetch(descriptor).first { return found }

        let cfg = TTSConfig(
            kind: .apple,
            language: "",
            voice: "",
            rate: 0.5,
            pitch: 1.0,
        )
        context.insert(cfg)
        try context.save()
        return cfg
    }
    
    func current(kind: TTSKind) throws -> TTSConfig? {
        var descriptor = FetchDescriptor<TTSConfig>(predicate: #Predicate { $0.kindRaw == kind.rawValue })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    @discardableResult
    func update(
        kind: TTSKind,
        language: String?,
        voice: String?,
        rate: Float?,
        pitch: Float?
    ) throws -> TTSConfig {
        let cfg = try getOrCreate(kind: kind)
        if let language { cfg.language = language }
        if let voice { cfg.voice = voice }
        if let rate { cfg.rate = rate }
        if let pitch { cfg.pitch = pitch }
        cfg.updatedAt = .now
        try context.save()
        return cfg
    }
}
