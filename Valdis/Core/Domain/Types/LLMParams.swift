//
//  LLMParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//
import Foundation

struct LLMParams: Codable, Equatable, Sendable {
    var maxContextMessages: Int?

    init(maxContextMessages: Int? = nil) {
        self.maxContextMessages = maxContextMessages
    }
}

extension LLMParams {
    static func from(data: Data?) -> LLMParams? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(LLMParams.self, from: data)
    }

    func toData() -> Data? { try? JSONEncoder().encode(self) }
}
