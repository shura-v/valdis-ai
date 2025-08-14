//
//  LLMEngine.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


protocol LLMEngine {
    func ping() async -> Bool
    func listModels() async throws -> [String]
}
