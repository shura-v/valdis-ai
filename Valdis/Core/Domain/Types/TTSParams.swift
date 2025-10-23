//
//  TTSParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//

import Foundation


struct TTSParams: Codable, Equatable, Sendable {
    var voiceID: String? = nil
    var rate: Float? = nil
    var pitch: Float? = nil
    var volume: Float? = nil
}

extension TTSParams {
    static func from(data: Data?) -> TTSParams? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(TTSParams.self, from: data)
    }

    func toData() -> Data? { try? JSONEncoder().encode(self) }
}
