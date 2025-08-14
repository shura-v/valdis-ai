//
//  TTSRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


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
