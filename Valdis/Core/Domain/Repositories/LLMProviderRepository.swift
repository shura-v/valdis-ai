//
//  LLMProviderRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


@MainActor
protocol LLMProviderRepository {
    func getOrCreate(kind: LLMProviderKind) throws -> LLMConfig
    func current(kind: LLMProviderKind) throws -> LLMConfig?
    @discardableResult func update(
        kind: LLMProviderKind,
        modelName: String?,
        baseURL: String?,
        secrets: Secrets
    ) throws -> LLMConfig
    func availableModels(kind: LLMProviderKind) async throws -> [String]
}
