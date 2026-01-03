import AVFoundation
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
        var languageCode: String?
        var selectedVoiceID: String?
        var isBusy: Bool = false
        var error: String?
        var isSelectionValid: Bool = false
        var languageMismatchMessage: String? {
            guard let languageCode = languageCode?.nonEmpty else { return nil }
            guard let selectedVoiceID,
                  let selectedVoice = voices.first(where: { $0.id == selectedVoiceID })
            else { return nil }
            let targetBase = Self.baseLanguageCode(languageCode)
            let voiceBase = Self.baseLanguageCode(selectedVoice.language)
            guard targetBase != voiceBase else { return nil }
            return "Voice language \(selectedVoice.language) does not match \(languageCode)"
        }
        var unsupportedLanguageError: String? {
            guard let languageCode else { return nil }
            let hasMatch = voices.contains { State.baseLanguageCode($0.language) == State.baseLanguageCode(languageCode) }
            return hasMatch ? nil : "Language \"\(languageCode)\" has no installed voices."
        }

        var voicesForSelectedLanguage: [TTSVoice] {
            guard let language = languageCode?.nonEmpty else {
                return voices
            }
            var filtered = voices.filter { State.baseLanguageCode($0.language) == State.baseLanguageCode(language) }
            if let selectedVoiceID,
               let selectedVoice = voices.first(where: { $0.id == selectedVoiceID }),
               filtered.contains(where: { $0.id == selectedVoiceID }) == false {
                filtered.insert(selectedVoice, at: 0)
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

        @discardableResult
        mutating func coerceSelections() -> Bool {
            guard voices.isEmpty == false else { return false }

            let availableVoices = voicesForSelectedLanguage
            let fallbackVoice = availableVoices.first ?? voices.first
            if let selectedVoiceID,
               availableVoices.contains(where: { $0.id == selectedVoiceID }) == false
            {
                self.selectedVoiceID = fallbackVoice?.id
                return true
            }

            if selectedVoiceID == nil, let fallbackVoice {
                selectedVoiceID = fallbackVoice.id
                return true
            }

            return false
        }

        static func baseLanguageCode(_ code: String) -> String {
            let lower = code.lowercased()
            if let dash = lower.firstIndex(of: "-") { return String(lower[..<dash]) }
            return lower
        }

        func localizedName(for languageCode: String) -> String {
            Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
        }

        // Sorting and normalization now happens inside the capability.
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case sharedLanguageUpdated(String?)
        case refreshVoices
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
