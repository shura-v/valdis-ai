//
//  STTRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


protocol STTRepository {
    func getOrCreate(kind: STTKind) throws -> STTConfig
    func current(kind: STTKind) throws -> STTConfig?
    @discardableResult func update(kind: STTKind, modelName: String?, language: String?) throws -> STTConfig
}
