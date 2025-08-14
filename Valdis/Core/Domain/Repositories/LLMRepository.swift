//
//  LLMRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


@MainActor
protocol LLMRepository {
    func getOrCreate(kind: LLMKind) throws -> LLMConfig
    func current(kind: LLMKind) throws -> LLMConfig?
    @discardableResult func update(
        kind: LLMKind,
        modelName: String?,
        baseURL: String?,
        secrets: Secrets
    ) throws -> LLMConfig
    func availableModels(kind: LLMKind) async throws -> [String]
}
