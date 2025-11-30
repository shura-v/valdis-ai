//
//  LLMParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//
import Foundation

struct LLMParams: Codable, Equatable, Sendable {
    var maxContextMessages: Int?
    var contextWindowTokens: Int?
    var userCustomPrompt: String?

    init(
        maxContextMessages: Int? = nil,
        contextWindowTokens: Int? = nil,
        userCustomPrompt: String? = nil
    ) {
        self.maxContextMessages = maxContextMessages
        self.contextWindowTokens = contextWindowTokens
        self.userCustomPrompt = userCustomPrompt
    }
}

extension LLMParams {
    static func from(data: Data?) -> LLMParams? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(LLMParams.self, from: data)
    }

    func toData() -> Data? { try? JSONEncoder().encode(self) }
}
