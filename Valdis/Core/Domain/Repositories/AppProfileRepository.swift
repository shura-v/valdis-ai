//
//  AppProfileRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


@MainActor
protocol AppProfileRepository {
    func get() throws -> AppProfile     // всегда возвращает одну и ту же строку (создаёт при отсутствии)

    // чтение
    func currentLLMKind() throws -> LLMProviderKind
    func currentSTTKind() throws -> STTKind
    func currentTTSKind() throws -> TTSKind

    // запись
    @discardableResult func setCurrentLLMKind(_ kind: LLMProviderKind) throws -> AppProfile
    @discardableResult func setCurrentSTTKind(_ kind: STTKind) throws -> AppProfile
    @discardableResult func setCurrentTTSKind(_ kind: TTSKind) throws -> AppProfile
}
