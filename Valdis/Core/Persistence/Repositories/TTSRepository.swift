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
    /// Вернуть конфигурацию для указанного вида TTS (или создать её с дефолтами).
    func getOrCreate() throws -> TTSConfig

    /// Точечное обновление. Передавай nil, чтобы поле не менять.
    @discardableResult
    func update(
        language: String?,
        voice: String?,
        rate: Double?,
        pitch: Double?
    ) throws -> TTSConfig
}

@MainActor
final class DefaultTTSRepository: TTSRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func getOrCreate() throws -> TTSConfig {
        let descriptor = FetchDescriptor<TTSConfig>()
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

    @discardableResult
    func update(
        language: String?,
        voice: String?,
        rate: Double?,
        pitch: Double?
    ) throws -> TTSConfig {
        let cfg = try getOrCreate()
        if let language { cfg.language = language }
        if let voice { cfg.voice = voice }
        if let rate { cfg.rate = rate }
        if let pitch { cfg.pitch = pitch }
        cfg.updatedAt = .now
        try context.save()
        return cfg
    }
}
