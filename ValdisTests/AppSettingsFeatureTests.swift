import ComposableArchitecture
import XCTest

@testable import Valdis

final class AppSettingsFeatureTests: XCTestCase {
    func testUseMacInferenceSettingsDefaultIsOn() {
        XCTAssertTrue(AppSettingsFeature.State().useMacInferenceSettingsForServerBacked)
    }

    func testNormalizedLanguageIdentifierPreservesGenericChinese() {
        XCTAssertEqual(AppSettingsFeature.normalizedLanguageIdentifier("zh"), "zh")
    }

    func testNormalizedLanguageIdentifierMapsRegionalSimplifiedChinese() {
        XCTAssertEqual(AppSettingsFeature.normalizedLanguageIdentifier("zh-CN"), "zh")
        XCTAssertEqual(AppSettingsFeature.normalizedLanguageIdentifier("zh-Hans"), "zh")
    }

    func testNormalizedLanguageIdentifierMapsTraditionalChineseToGenericChinese() {
        XCTAssertEqual(AppSettingsFeature.normalizedLanguageIdentifier("zh-TW"), "zh")
        XCTAssertEqual(AppSettingsFeature.normalizedLanguageIdentifier("zh-HK"), "zh")
        XCTAssertEqual(AppSettingsFeature.normalizedLanguageIdentifier("zh-Hant"), "zh")
    }

    func testAppleFoundationLocalePreservesGenericChineseLocale() {
        XCTAssertEqual(AppLanguage.appleFoundationLocale(for: "zh")?.identifier, "zh")
        XCTAssertEqual(AppLanguage.appleFoundationLocale(for: "zh-Hant")?.identifier, "zh")
    }

    func testAppleFoundationValidationLocaleResolvesBaseLanguageAgainstSupportedLanguages() {
        let supported: Set<Locale.Language> = [
            Locale.Language(identifier: "pt-BR"),
            Locale.Language(identifier: "fr-FR")
        ]

        let portuguese = AppLanguage.appleFoundationSupportedLanguageIdentifier(for: "pt", supportedLanguages: supported)
        let french = AppLanguage.appleFoundationSupportedLanguageIdentifier(for: "fr", supportedLanguages: supported)

        XCTAssertEqual(portuguese.flatMap(AppLanguage.normalizedSettingsLanguageIdentifier), "pt")
        XCTAssertEqual(french.flatMap(AppLanguage.normalizedSettingsLanguageIdentifier), "fr")
    }

    func testAppleFoundationValidationResolvesGenericChineseAgainstAdvertisedLocales() {
        let supported: Set<Locale.Language> = [
            Locale.Language(identifier: "zh-CN"),
            Locale.Language(identifier: "zh-TW")
        ]

        let resolved = AppLanguage.appleFoundationSupportedLanguageIdentifier(for: "zh", supportedLanguages: supported)

        XCTAssertEqual(resolved.flatMap(AppLanguage.normalizedSettingsLanguageIdentifier), "zh")
    }

    func testAppleTTSLanguageMatchingUsesGenericChineseForAppLanguage() {
        XCTAssertTrue(
            AppLanguage.matchesAppleTTSVoiceLanguage(
                settingsLanguageCode: "zh",
                voiceLanguage: "zh-CN"
            )
        )
        XCTAssertTrue(
            AppLanguage.matchesAppleTTSVoiceLanguage(
                settingsLanguageCode: "zh",
                voiceLanguage: "zh-TW"
            )
        )
    }

    func testDefaultsSnapshotNormalizesLegacyLanguageOnLaunch() {
        let suiteName = "AppSettingsFeatureTests.defaults.\(UUID().uuidString)"
        let defaults = UserDefaultsService(suiteName: suiteName)
        let suite = UserDefaults(suiteName: suiteName)
        defer {
            suite?.removePersistentDomain(forName: suiteName)
        }

        defaults.set("zh-TW", forKey: .languageCode)
        let snapshot = AppSettingsFeature.State.defaultsSnapshot(from: defaults)

        XCTAssertEqual(snapshot.languageCode, "zh")
    }

    @MainActor
    func testSetLanguageCodeNormalizesLegacyChinese() async {
        let store = TestStore(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
        }

        await store.send(AppSettingsFeature.Action.setLanguageCode("zh-TW")) {
            $0.languageCode = "zh"
        }
    }

    func testAppleTTSDisambiguationLabelUsesReadableLocaleLabels() {
        let simplified = AppLanguage.appleTTSDisambiguationLabel(for: "zh-CN")
        let traditional = AppLanguage.appleTTSDisambiguationLabel(for: "zh-TW")

        XCTAssertFalse(simplified.isEmpty)
        XCTAssertFalse(traditional.isEmpty)
        XCTAssertNotEqual(simplified, traditional)
    }

    @MainActor
    func testAppSettingsClientSetLanguageCodeUpdatesState() async {
        let store = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
        }

        let client = AppSettingsClient.live(store: store)
        await client.setLanguageCode("fr")

        let language = store.withState(\.languageCode)
        XCTAssertEqual(language, "fr")
    }

    @MainActor
    func testObservedLanguageChangeNormalizesLanguageCode() async {
        let store = TestStore(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        } withDependencies: {
            $0.defaults = .testValue
        }

        await store.send(.defaultsLanguageChanged("zh")) {
            $0.languageCode = "zh"
        }
    }
}
