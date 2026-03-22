import ComposableArchitecture
import Foundation
import Logging
import TTSKit

@Reducer
struct TTSSelectionFeature {
    @ObservableState
    struct State: Equatable {
        struct DownloadContext: Equatable {
            var instanceId: UUID
            var modelId: String
        }

        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
        var voices: [TTSVoice] = []
        var languageCode: String?
        var selectedModelID: String?
        var selectedVoiceID: String?
        var isBusy: Bool = false
        var installedSize: Int64 = 0
        var isSelectionComplete: Bool = false
        var isDownloading: Bool = false
        var downloadFraction: Double?
        var activeDownload: DownloadContext?
        var showDeleteConfirmation: Bool = false
        var error: String?
        var isSelectionValid: Bool = false
        var isTtsKitProvider: Bool { provider?.kind == .ttsKit }
        var supportedModels: [TTSModelVariant] { TTSModelVariant.allCases }
        var selectedModelVariant: TTSModelVariant? {
            guard let selectedModelID, let normalized = selectedModelID.nonEmpty else { return nil }
            return TTSModelVariant(rawValue: normalized)
        }
        var modelID: String { selectedModelVariant?.rawValue ?? TTSModelVariant.defaultForCurrentPlatform.rawValue }
        var modelDisplayName: String { selectedModelVariant?.displayName ?? TTSModelVariant.defaultForCurrentPlatform.displayName }
        var isModelInstalled: Bool { installedSize > 0 && isSelectionComplete }
        var hasIncompleteDownload: Bool { installedSize > 0 && isSelectionComplete == false }
        var isModelReady: Bool {
            guard isTtsKitProvider, isModelInstalled else { return false }
            guard let sessionState else { return false }
            guard sessionState.phase == .connected else { return false }
            return sessionState.provider?.id == provider?.id
        }
        var percentText: String {
            guard let fraction = downloadFraction else { return "0%" }
            return "\(Int((fraction * 100).rounded()))%"
        }

        var languageMismatchMessage: String? {
            guard isTtsKitProvider == false else { return nil }
            guard let languageCode = languageCode?.nonEmpty else { return nil }
            guard let selectedVoiceID,
                  let selectedVoice = voices.first(where: { $0.id == selectedVoiceID })
            else { return nil }
            guard AppLanguage.matchesAppleTTSVoiceLanguage(
                settingsLanguageCode: languageCode,
                voiceLanguage: selectedVoice.language
            ) == false else {
                return nil
            }
            let voiceLanguage = AppLanguage.normalizedSettingsLanguageIdentifier(selectedVoice.language)
                .map { AppLanguage.displayName(for: $0) }
                ?? AppLanguage.appleTTSDisambiguationLabel(for: selectedVoice.language)
            return """
            Voice language \(voiceLanguage) does not match \(AppLanguage.displayName(for: languageCode))
            """
        }
        var unsupportedLanguageError: String? {
            guard isTtsKitProvider == false else { return nil }
            guard let languageCode else { return nil }
            let hasMatch = voices.contains {
                AppLanguage.matchesAppleTTSVoiceLanguage(
                    settingsLanguageCode: languageCode,
                    voiceLanguage: $0.language
                )
            }
            return hasMatch ? nil : "Language \"\(languageCode)\" has no installed voices."
        }
        var ttsKitUnsupportedLanguageMessage: String? {
            guard isTtsKitProvider else { return nil }
            guard let languageCode, languageCode.isEmpty == false else { return nil }
            guard let supportedLanguages = sessionState?.supportedLanguages, supportedLanguages.isEmpty == false else {
                return nil
            }

            let normalizedLanguage = AppLanguage.normalizedSettingsLanguageIdentifier(languageCode) ?? languageCode.lowercased()
            guard supportedLanguages.contains(normalizedLanguage) == false else { return nil }

            let supportedList = supportedLanguages
                .sorted()
                .map { AppLanguage.displayName(for: $0) }
                .joined(separator: ", ")
            return """
            TTSKit does not support \(AppLanguage.displayName(for: languageCode)) 😔. Supported languages: \(supportedList)
            """
        }

        var voicesForSelectedLanguage: [TTSVoice] {
            guard isTtsKitProvider == false else {
                return voices
            }
            guard let language = languageCode?.nonEmpty else {
                return voices
            }
            let filtered = voices.filter {
                AppLanguage.matchesAppleTTSVoiceLanguage(
                    settingsLanguageCode: language,
                    voiceLanguage: $0.language
                )
            }
            if let selectedVoiceID,
               let selectedVoice = voices.first(where: { $0.id == selectedVoiceID }),
               filtered.contains(where: { $0.id == selectedVoiceID }) == false {
                return [selectedVoice] + filtered
            }
            return filtered
        }

        var hasValidSelection: Bool {
            guard let selectedVoiceID, !selectedVoiceID.isEmpty else { return false }
            return voices.contains(where: { $0.id == selectedVoiceID })
        }

        mutating func updateSelection(from snapshot: RoleSelectionSnapshot<TTSParams>?) {
            if let paramsVoice = snapshot?.params?.voiceID?.nonEmpty {
                selectedVoiceID = paramsVoice
            } else {
                selectedVoiceID = snapshot?.resourceID.nonEmpty
            }
            selectedModelID = snapshot?.resourceID.nonEmpty
        }

        // Sorting and normalization now happens inside the capability.
    }

    enum Action: Equatable {
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case sharedLanguageUpdated(String?)
        case refreshVoices
        case selectModel(String?)
        case selectVoice(String?)
        case validateSelection
        case applySelection
        case downloadModel
        case cancelDownload
        case deleteModel
        case setDeleteConfirmation(Bool)
        case response(Response)
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.storageClient) var storageClient
    let logger = Logger(label: "Setup.TTSSelectionFeature")

    enum CancelID: Hashable {
        case ttsVoices(UUID)
        case ttsDownload(UUID, String)
    }

    var body: some ReducerOf<Self> {
        Reduce(self.reduce)
    }
}
