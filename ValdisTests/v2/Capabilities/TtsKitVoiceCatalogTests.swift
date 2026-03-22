import Testing
import TTSKit
@testable import Valdis

struct TtsKitVoiceCatalogTests {
    @Test
    func supportedLanguagesUseAppLanguageCodes() {
        #expect(
            TtsKitVoiceCatalog.supportedLanguages == [
                "en", "zh", "ja", "ko", "de", "fr", "ru", "pt", "es", "it"
            ]
        )
    }

    @Test
    func voiceIDRoundTripsSpeaker() {
        let voiceID = Qwen3Speaker.onoAnna.rawValue

        let resolved = TtsKitVoiceCatalog.resolveVoiceID(voiceID)

        #expect(resolved == .onoAnna)
    }

    @Test
    func voicesExposeSpeakerInventory() {
        #expect(TtsKitVoiceCatalog.voices.count == Qwen3Speaker.allCases.count)

        let onoAnna = TtsKitVoiceCatalog.voices.first {
            $0.id == Qwen3Speaker.onoAnna.rawValue
        }

        #expect(onoAnna?.name == "Ono Anna")
        #expect(onoAnna?.language == "")
        #expect(onoAnna?.gender == .female)
    }

    @Test
    func resolveLanguageCodeUsesAppLanguageCodes() {
        #expect(TtsKitVoiceCatalog.resolveLanguageCode("ru-RU") == .russian)
        #expect(TtsKitVoiceCatalog.resolveLanguageCode("en") == .english)
    }
}
