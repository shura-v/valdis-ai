//
//  TTSParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//

import Foundation

enum TTSVoiceGender: String, Codable, Equatable, Sendable {
    case female
    case male
    case unknown
}

extension TTSVoiceGender {
    var avatarGender: AvatarGender {
        switch self {
        case .female:
            return .female
        case .male:
            return .male
        case .unknown:
            return .unknown
        }
    }

    var normalizedForInference: TTSVoiceGender {
        switch self {
        case .female:
            return .female
        case .male, .unknown:
            return .male
        }
    }
}

struct TTSVoice: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var language: String
    var quality: Int
    var genderRaw: String

    init(
        id: String,
        name: String,
        language: String,
        quality: Int = 2,
        gender: TTSVoiceGender = .unknown
    ) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
        self.genderRaw = gender.rawValue
    }

    var gender: TTSVoiceGender {
        get { TTSVoiceGender(rawValue: genderRaw) ?? .unknown }
        set { genderRaw = newValue.rawValue }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case language
        case quality
        case genderRaw = "gender"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        language = try container.decode(String.self, forKey: .language)
        quality = try container.decodeIfPresent(Int.self, forKey: .quality) ?? 2
        genderRaw = try container.decodeIfPresent(String.self, forKey: .genderRaw) ?? TTSVoiceGender.unknown.rawValue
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
