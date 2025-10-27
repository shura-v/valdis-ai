//
//  TTSParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//

import Foundation

struct TTSVoice: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var language: String

    init(id: String, name: String, language: String) {
        self.id = id
        self.name = name
        self.language = language
    }
}

extension TTSVoice {
    static let empty = TTSVoice(id: "", name: "", language: "")
}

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
