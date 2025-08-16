//
//  LLMProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


protocol LLMProvider {
    func probeConnection() async throws
    func listModels() async throws -> [String]
}
