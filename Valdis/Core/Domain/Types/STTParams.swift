//
//  STTParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//
import Foundation

struct STTParams: Codable, Equatable, Sendable {
    // Empty for now
}

extension STTParams {
    static func from(data: Data?) -> STTParams? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(STTParams.self, from: data)
    }

    func toData() -> Data? { try? JSONEncoder().encode(self) }
}

