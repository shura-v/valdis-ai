import Foundation
import TTSKit

enum TtsKitVoiceCatalog {
    private static let languageCodes: [Qwen3Language: String] = [
        .english: "en",
        .chinese: "zh",
        .japanese: "ja",
        .korean: "ko",
        .german: "de",
        .french: "fr",
        .russian: "ru",
        .portuguese: "pt",
        .spanish: "es",
        .italian: "it",
    ]

    private static let voiceGenders: [Qwen3Speaker: TTSVoiceGender] = [
        .ryan: .male,
        .aiden: .male,
        .eric: .male,
        .dylan: .male,
        .uncleFu: .male,
        .onoAnna: .female,
        .sohee: .female,
        .serena: .female,
        .vivian: .female,
    ]

    static let supportedLanguages: [String] = Qwen3Language.allCases.map(languageCode(for:))

    static let voices: [TTSVoice] = Qwen3Speaker.allCases.map { speaker in
        TTSVoice(
            id: speaker.rawValue,
            name: speaker.displayName,
            language: "",
            quality: 2,
            gender: gender(for: speaker)
        )
    }

    static func resolveVoiceID(_ voiceID: String) -> Qwen3Speaker? {
        Qwen3Speaker(rawValue: voiceID)
    }

    static func resolveLanguageCode(_ languageCode: String?) -> Qwen3Language? {
        let normalized = AppLanguage.normalizedSettingsLanguageIdentifier(languageCode?.nonEmpty)
            ?? languageCode?.nonEmpty?.lowercased()
        switch normalized {
        case "en":
            return .english
        case "zh":
            return .chinese
        case "ja":
            return .japanese
        case "ko":
            return .korean
        case "de":
            return .german
        case "fr":
            return .french
        case "ru":
            return .russian
        case "pt":
            return .portuguese
        case "es":
            return .spanish
        case "it":
            return .italian
        default:
            return nil
        }
    }

    static func languageCode(for language: Qwen3Language) -> String {
        languageCodes[language] ?? language.rawValue
    }

    static func gender(for speaker: Qwen3Speaker) -> TTSVoiceGender {
        voiceGenders[speaker] ?? .unknown
    }
}
