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
    var quality: Int

    init(id: String, name: String, language: String, quality: Int = 2) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        language = try container.decode(String.self, forKey: .language)
        quality = try container.decodeIfPresent(Int.self, forKey: .quality) ?? 2
    }
}

extension TTSVoice {
    static let empty = TTSVoice(id: "", name: "", language: "", quality: 2)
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
