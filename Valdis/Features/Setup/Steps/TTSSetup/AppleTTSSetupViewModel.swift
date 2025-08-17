import AVFoundation
//
//  AppleTTSSetupVM.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import Foundation
import Observation

struct AppleTTSParams: Codable {
    var voiceId: String? = nil
    var rate: Float? = nil
    var pitch: Float? = nil
    var volume: Float? = nil
}

@MainActor
@Observable
final class AppleTTSSetupVM {
    @ObservationIgnored
    var deps: AppDependencies?

    @ObservationIgnored
    var instanceId: UUID? = nil

    // State
    var allVoices: [AVSpeechSynthesisVoice] = []
    var selectedLanguage: String? = nil
    var selectedVoiceID: String? = nil
    var isLoadingVoices: Bool = false
    var errorMessage: String? = nil

    func updateVoices() {
        allVoices = AVSpeechSynthesisVoice.speechVoices()
    }

    // MARK: - Derived
    var availableLanguages: [String] {
        let bases = Set(allVoices.map { baseLanguageCode($0.language) })
        return Array(bases).sorted { localizedName(for: $0) < localizedName(for: $1) }
    }

    var voicesForSelectedLanguage: [AVSpeechSynthesisVoice] {
        allVoices
            .filter { isEligibleVoice($0) }
            .sorted { $0.name < $1.name }
    }

    var formValid: Bool {
        selectedLanguage != nil && selectedLanguage?.isEmpty == false && selectedVoiceID != nil
            && selectedVoiceID?.isEmpty == false
    }

    // MARK: - Public API
    func attach(deps: AppDependencies, instanceId: UUID?) {
        self.deps = deps
        self.instanceId = instanceId
    }

    @MainActor
    func loadInitial(deps: AppDependencies, instanceId: UUID?) {
        attach(deps: deps, instanceId: instanceId)
        updateVoices()

        // Prefill from RoleSelection (resourceID = language, params.voiceId = voice)
        if let snap = deps.roleSelection.get(capability: .tts) {
            let lang = snap.resourceID
            selectedLanguage = lang.isEmpty ? nil : baseLanguageCode(lang)
            if !snap.paramsJSON.isEmpty,
                let params = try? JSONDecoder().decode(AppleTTSParams.self, from: snap.paramsJSON)
            {
                selectedVoiceID = params.voiceId
            }
        }

        // If nothing from repo, try system preferred
        if selectedLanguage == nil {
            if let preferred = Locale.preferredLanguages.first {
                let preferredBase = baseLanguageCode(preferred)
                if availableLanguages.contains(preferredBase) {
                    selectedLanguage = preferredBase
                } else if let first = availableLanguages.first {
                    selectedLanguage = first
                }
            } else if let first = availableLanguages.first {
                selectedLanguage = first
            }
        }

        coerceSelections()
        persistAll()
    }

    func refreshVoices() {
        isLoadingVoices = true
        errorMessage = nil

        updateVoices()
        coerceSelections()
        persistAll()
        isLoadingVoices = false
    }

    func onSelectLanguage(_ new: String?) {
        selectedLanguage = new
        coerceSelections()
        persistLanguage()
    }

    func onSelectVoice(_ id: String?) {
        if let voice = id {
            selectedVoiceID = voice
            persistVoice()
        }
    }

    // MARK: - Helpers
    func baseLanguageCode(_ code: String) -> String {
        if let dash = code.firstIndex(of: "-") { return String(code[..<dash]) }
        return code
    }

    func localizedName(for languageCode: String) -> String {
        Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
    }

    func isEligibleVoice(_ v: AVSpeechSynthesisVoice) -> Bool {
        if let selectedLanguage {
            if baseLanguageCode(v.language) != selectedLanguage { return false }
        }
        switch v.quality {
        case .enhanced, .premium:
            break
        default:
            return false
        }
        return true
    }

    func coerceSelections() {
        selectedLanguage = {
            if let lang = selectedLanguage, availableLanguages.contains(lang) {
                return lang
            }
            return availableLanguages.first
        }()

        if selectedLanguage == nil {
            selectedVoiceID = nil
            return
        }

        let candidateVoices: [AVSpeechSynthesisVoice] =
            allVoices
            .filter {
                v in
                baseLanguageCode(v.language) == selectedLanguage
                    && (v.quality == .enhanced || v.quality == .premium)
            }
            .sorted {
                $0.name < $1.name
            }

        selectedVoiceID = {
            if let id = selectedVoiceID, candidateVoices.contains(where: { $0.identifier == id }) { return id }
            return candidateVoices.first?.identifier
        }()

    }

    func persistAll() {
        guard let deps, let instanceId else {
            assertionFailure("AppleTTSSetupVM.persistAll called before attach(deps:instanceId:)")
            return
        }
        deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: instanceId,
            resourceID: selectedLanguage,
            params: AppleTTSParams(voiceId: selectedVoiceID),
            clearParams: false
        )
    }

    func persistLanguage() {
        guard let deps, let instanceId else {
            assertionFailure("AppleTTSSetupVM.persistLanguage called before attach(deps:instanceId:)")
            return
        }
        deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: instanceId,
            resourceID: selectedLanguage,
            params: Optional<AppleTTSParams>.none,
            clearParams: true
        )
    }

    func persistVoice() {
        guard let deps, let instanceId else {
            assertionFailure("AppleTTSSetupVM.persistVoice called before attach(deps:instanceId:)")
            return
        }
        deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: instanceId,
            resourceID: nil,  // keep current language as resource
            params: AppleTTSParams(voiceId: selectedVoiceID),
            clearParams: false
        )
    }
}
