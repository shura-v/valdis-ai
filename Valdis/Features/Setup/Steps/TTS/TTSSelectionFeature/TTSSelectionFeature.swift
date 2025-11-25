import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct TTSSelectionFeature {
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
        var voices: [TTSVoice] = []
        var languages: [String] = []
        var selectedLanguage: String?
        var selectedVoiceID: String?
        var isBusy: Bool = false
        var error: String?
        var isSelectionValid: Bool = false

        var voicesForSelectedLanguage: [TTSVoice] {
            guard let language = selectedLanguage else { return [] }
            return
                voices
                .filter { State.baseLanguageCode($0.language) == language }
                .sorted { $0.name < $1.name }
        }

        var hasValidSelection: Bool {
            guard let selectedLanguage, !selectedLanguage.isEmpty else { return false }
            guard let selectedVoiceID, !selectedVoiceID.isEmpty else { return false }
            return true
        }

        var localizedLanguages: [String] {
            languages
                .sorted { localizedName(for: $0) < localizedName(for: $1) }
        }

        func languageLabel(for languageCode: String) -> String {
            localizedName(for: languageCode)
        }

        mutating func updateSelection(from snapshot: RoleSelectionSnapshot<TTSParams>?) {
            selectedLanguage = snapshot?.resourceID
            selectedVoiceID = snapshot?.params?.voiceID
        }

        mutating func applyLanguages(_ languages: [String]) {
            self.languages = languages
        }

        @discardableResult
        mutating func coerceSelections() -> Bool {
            var didMutate = false
            let sortedLanguages = localizedLanguages
            if sortedLanguages.isEmpty {
                if selectedLanguage != nil || selectedVoiceID != nil {
                    selectedLanguage = nil
                    selectedVoiceID = nil
                    didMutate = true
                }
                return didMutate
            }

            if let selectedLanguage, sortedLanguages.contains(selectedLanguage) == false {
                self.selectedLanguage = sortedLanguages.first
                didMutate = true
            } else if selectedLanguage == nil {
                selectedLanguage = sortedLanguages.first
                didMutate = true
            }

            guard let currentLanguage = selectedLanguage else {
                if selectedVoiceID != nil {
                    selectedVoiceID = nil
                    didMutate = true
                }
                return didMutate
            }

            let voicesForLanguage =
                voices
                .filter { State.baseLanguageCode($0.language) == currentLanguage }
                .sorted { $0.name < $1.name }

            if let selectedVoiceID,
                voicesForLanguage.contains(where: { $0.id == selectedVoiceID }) == false
            {
                self.selectedVoiceID = voicesForLanguage.first?.id
                didMutate = true
            } else if selectedVoiceID == nil {
                selectedVoiceID = voicesForLanguage.first?.id
                didMutate = true
            }

            return didMutate
        }

        static func baseLanguageCode(_ code: String) -> String {
            let lower = code.lowercased()
            if let dash = lower.firstIndex(of: "-") { return String(lower[..<dash]) }
            return lower
        }

        func localizedName(for languageCode: String) -> String {
            Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
        }
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case refreshLanguages
        case refreshVoices
        case selectLanguage(String?)
        case selectVoice(String?)
        case validateSelection
        case applySelection
        case response(Response)
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.storageClient) var storageClient
    let logger = Logger(label: "Setup.TTSSelectionFeature")

    enum CancelID: Hashable {
        case ttsVoices(UUID)
    }

    var body: some ReducerOf<Self> {
        Reduce(self.reduce)
    }
}
