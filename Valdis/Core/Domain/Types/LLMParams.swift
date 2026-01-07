//
//  LLMParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//
import Foundation

struct LLMParams: Codable, Equatable, Sendable {
    var contextBudgetTokens: Int?
    var maxOutputTokens: Int?
    var userCustomPrompt: String?

    init(
        contextBudgetTokens: Int? = nil,
        maxOutputTokens: Int? = LLMParams.defaultMaxOutputTokens,
        userCustomPrompt: String? = nil
    ) {
        self.contextBudgetTokens = contextBudgetTokens
        self.maxOutputTokens = maxOutputTokens
        self.userCustomPrompt = userCustomPrompt
    }
}

extension LLMParams {
    static let minMaxOutputTokens = 250
    static let defaultMaxOutputTokens = 1_000
    static let outputTokensStep = 250

    static func from(data: Data?) -> LLMParams? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(LLMParams.self, from: data)
    }

    func toData() -> Data? { try? JSONEncoder().encode(self) }

    func sanitizedMaxOutputTokens(maxCap: Int) -> Int {
        let raw = maxOutputTokens ?? Self.defaultMaxOutputTokens
        let clamped = max(Self.minMaxOutputTokens, min(raw, maxCap))
        let remainder = clamped % Self.outputTokensStep
        return clamped - remainder
    }
}
