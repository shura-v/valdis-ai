//
//  LLMParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//
import Foundation

struct LLMParams: Codable, Equatable, Sendable {
    var temperature: Double?
    var maxPromptTokens: Int?
    var maxOutputTokens: Int?
    var userCustomPrompt: String?

    init(
        temperature: Double? = LLMParams.defaultTemperature,
        maxPromptTokens: Int? = nil,
        maxOutputTokens: Int? = LLMParams.defaultMaxOutputTokens,
        userCustomPrompt: String? = nil
    ) {
        self.temperature = temperature
        self.maxPromptTokens = maxPromptTokens
        self.maxOutputTokens = maxOutputTokens
        self.userCustomPrompt = userCustomPrompt
    }
}

extension LLMParams {
    static let minTemperature = 0.0
    static let maxTemperature = 1.0
    static let defaultTemperature = 0.7
    static let temperatureStep = 0.1
    static let minMaxOutputTokens = 500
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

    func sanitizedTemperature() -> Double {
        let raw = temperature ?? Self.defaultTemperature
        let clamped = max(Self.minTemperature, min(raw, Self.maxTemperature))
        let scaled = (clamped * 10).rounded()
        return scaled / 10
    }
}
