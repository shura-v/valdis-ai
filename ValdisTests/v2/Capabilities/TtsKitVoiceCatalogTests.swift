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
    func voiceIDRoundTripsSpeakerAndLanguage() {
        let voiceID = TtsKitVoiceCatalog.makeVoiceID(
            speaker: .onoAnna,
            language: .japanese
        )

        let resolved = TtsKitVoiceCatalog.resolveVoiceID(voiceID)

        #expect(resolved?.speaker == .onoAnna)
        #expect(resolved?.language == .japanese)
    }

    @Test
    func voicesExposeCrossProductInventory() {
        #expect(TtsKitVoiceCatalog.voices.count == 90)

        let japaneseOnoAnna = TtsKitVoiceCatalog.voices.first {
            $0.id == "ono-anna|japanese"
        }

        #expect(japaneseOnoAnna?.name == "Ono Anna")
        #expect(japaneseOnoAnna?.language == "ja")
        #expect(japaneseOnoAnna?.gender == .female)
    }
}
