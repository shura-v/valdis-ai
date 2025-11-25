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
        var unsupportedLanguageError: String? {
            guard let languageCode else { return nil }
            let hasMatch = voices.contains { State.baseLanguageCode($0.language) == State.baseLanguageCode(languageCode) }
            return hasMatch ? nil : "Language \"\(languageCode)\" has no installed voices."
        }

        var voicesForSelectedLanguage: [TTSVoice] {
            guard let language = languageCode?.nonEmpty else {
                return Self.normalizedVoices(voices)
            }
            let filtered = voices
                .filter { State.baseLanguageCode($0.language) == State.baseLanguageCode(language) }
            return Self.normalizedVoices(filtered)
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
            var didMutate = false
            guard voices.isEmpty == false else { return didMutate }

            let availableVoices = voicesForSelectedLanguage
            if let selectedVoiceID,
                availableVoices.contains(where: { $0.id == selectedVoiceID }) == false
            {
                self.selectedVoiceID = availableVoices.first?.id ?? Self.normalizedVoices(voices).first?.id
                didMutate = true
            } else if selectedVoiceID == nil {
                selectedVoiceID = availableVoices.first?.id ?? Self.normalizedVoices(voices).first?.id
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

        static func normalizedVoices(_ voices: [TTSVoice]) -> [TTSVoice] {
            sortVoices(voices).reduce(into: ([TTSVoice](), Set<String>())) { acc, voice in
                let key = voice.name.lowercased()
                if acc.1.insert(key).inserted {
                    acc.0.append(voice)
                }
            }.0
        }

        static func sortVoices(_ voices: [TTSVoice]) -> [TTSVoice] {
            voices.sorted { lhs, rhs in
                if lhs.quality != rhs.quality { return lhs.quality < rhs.quality }
                return lhs.name < rhs.name
            }
        }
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
