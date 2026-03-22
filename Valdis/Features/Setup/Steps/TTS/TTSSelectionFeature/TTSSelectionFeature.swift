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
        var modelID: String { TTSModelVariant.defaultForCurrentPlatform.rawValue }
        var modelDisplayName: String { TTSModelVariant.defaultForCurrentPlatform.displayName }
        var isModelInstalled: Bool { installedSize > 0 && isSelectionComplete }
        var hasIncompleteDownload: Bool { installedSize > 0 && isSelectionComplete == false }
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

        var voicesForSelectedLanguage: [TTSVoice] {
            guard let language = languageCode?.nonEmpty else {
                return voices
            }
            let filtered: [TTSVoice]
            if isTtsKitProvider {
                let normalizedLanguage = AppLanguage.normalizedSettingsLanguageIdentifier(language) ?? language.lowercased()
                filtered = voices.filter { voice in
                    let normalizedVoiceLanguage = AppLanguage.normalizedSettingsLanguageIdentifier(voice.language)
                        ?? voice.language.lowercased()
                    return normalizedVoiceLanguage == normalizedLanguage
                }
            } else {
                filtered = voices.filter {
                    AppLanguage.matchesAppleTTSVoiceLanguage(
                        settingsLanguageCode: language,
                        voiceLanguage: $0.language
                    )
                }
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
        }

        // Sorting and normalization now happens inside the capability.
    }

    enum Action: Equatable {
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case sharedLanguageUpdated(String?)
        case refreshVoices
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
