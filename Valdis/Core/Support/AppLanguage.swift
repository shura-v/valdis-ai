import Foundation

enum AppLanguage {
    private static let uiEnglishLocale = Locale(identifier: "en")

    static func normalizedSettingsLanguageIdentifier(_ identifier: String?) -> String? {
        guard let trimmed = identifier?.trimmingCharacters(in: .whitespacesAndNewlines), trimmed.isEmpty == false else {
            return nil
        }

        let locale = Locale(identifier: trimmed)
        let normalized = locale.identifier.replacingOccurrences(of: "_", with: "-")
        let lowered = normalized.lowercased()

        if let dash = lowered.firstIndex(of: "-") {
            return String(lowered[..<dash])
        }
        return lowered
    }

    static func displayName(for settingsLanguageCode: String, locale: Locale = uiEnglishLocale) -> String {
        locale.localizedString(forLanguageCode: settingsLanguageCode) ?? settingsLanguageCode
    }

    static func matchesAppleTTSVoiceLanguage(
        settingsLanguageCode: String?,
        voiceLanguage: String
    ) -> Bool {
        guard let target = normalizedSettingsLanguageIdentifier(settingsLanguageCode),
              let voice = normalizedSettingsLanguageIdentifier(voiceLanguage) else {
            return false
        }
        return matchesNormalizedLanguageIdentifier(target, supportedLanguageCode: voice)
    }

    static func appleFoundationLocale(for settingsLanguageCode: String?) -> Locale? {
        guard let normalized = normalizedSettingsLanguageIdentifier(settingsLanguageCode) else { return nil }
        return Locale(identifier: normalized)
    }

    static func appleFoundationSupportedLanguageIdentifier(
        for settingsLanguageCode: String?,
        supportedLanguages: Set<Locale.Language>
    ) -> String? {
        guard let normalized = normalizedSettingsLanguageIdentifier(settingsLanguageCode) else { return nil }
        let candidates = supportedLanguages
            .map(appleFoundationLanguageIdentifier(for:))
            .sorted()

        if let exact = candidates.first(where: { $0.lowercased() == normalized }) {
            return exact
        }

        return candidates.first { candidate in
            normalizedSettingsLanguageIdentifier(candidate) == normalized
        }
    }

    static func appleFoundationLanguageIdentifier(for language: Locale.Language) -> String {
        let code = language.languageCode?.identifier
        let script = language.script?.identifier
        let region = language.region?.identifier

        var parts: [String] = []
        if let code {
            parts.append(code)
        }
        if let script {
            parts.append(script)
        }
        if let region {
            parts.append(region)
        }

        return parts.isEmpty ? String(describing: language) : parts.joined(separator: "-")
    }

    static func appleTTSDisambiguationLabel(for voiceLanguage: String, locale: Locale = uiEnglishLocale) -> String {
        let normalized = voiceLanguage.replacingOccurrences(of: "_", with: "-")
        let localized = locale.localizedString(forIdentifier: normalized) ?? normalized
        return localized
            .replacingOccurrences(of: " (", with: " - ")
            .replacingOccurrences(of: ")", with: "")
    }

    static func matchesNormalizedLanguageIdentifier(
        _ requestedLanguageCode: String,
        supportedLanguageCode: String
    ) -> Bool {
        let requested = normalizedSettingsLanguageIdentifier(requestedLanguageCode)
            ?? requestedLanguageCode.lowercased()
        let supported = normalizedSettingsLanguageIdentifier(supportedLanguageCode)
            ?? supportedLanguageCode.lowercased()

        if requested == supported {
            return true
        }

        return false
    }
}
