import Foundation
import TTSKit

enum TtsKitVoiceCatalog {
    static let supportedLanguages: [String] = Qwen3Language.allCases.map(languageCode(for:))

    static let voices: [TTSVoice] = Qwen3Speaker.allCases.flatMap { speaker in
        Qwen3Language.allCases.map { language in
            TTSVoice(
                id: makeVoiceID(speaker: speaker, language: language),
                name: speaker.displayName,
                language: languageCode(for: language),
                quality: 2,
                gender: gender(for: speaker)
            )
        }
    }

    static func makeVoiceID(
        speaker: Qwen3Speaker,
        language: Qwen3Language
    ) -> String {
        "\(speaker.rawValue)|\(language.rawValue)"
    }

    static func resolveVoiceID(_ voiceID: String) -> (speaker: Qwen3Speaker, language: Qwen3Language)? {
        let components = voiceID.split(separator: "|", omittingEmptySubsequences: false)
        guard components.count == 2 else { return nil }
        guard let speaker = Qwen3Speaker(rawValue: String(components[0])) else { return nil }
        guard let language = Qwen3Language(rawValue: String(components[1])) else { return nil }
        return (speaker, language)
    }

    static func languageCode(for language: Qwen3Language) -> String {
        switch language {
        case .english:
            return "en"
        case .chinese:
            return "zh"
        case .japanese:
            return "ja"
        case .korean:
            return "ko"
        case .german:
            return "de"
        case .french:
            return "fr"
        case .russian:
            return "ru"
        case .portuguese:
            return "pt"
        case .spanish:
            return "es"
        case .italian:
            return "it"
        }
    }

    static func gender(for speaker: Qwen3Speaker) -> TTSVoiceGender {
        switch speaker {
        case .ryan, .aiden, .eric, .dylan, .uncleFu:
            return .male
        case .onoAnna, .sohee, .serena, .vivian:
            return .female
        }
    }
}
