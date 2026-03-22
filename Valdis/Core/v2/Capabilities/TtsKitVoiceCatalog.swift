import Foundation
import TTSKit

enum TtsKitVoiceCatalog {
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
