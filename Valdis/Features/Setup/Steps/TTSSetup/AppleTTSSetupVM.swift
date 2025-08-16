//
//  AppleTTSSetupVM.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import Foundation
import Observation
import AVFoundation

@MainActor
@Observable
final class AppleTTSSetupVM {
    @ObservationIgnored
    var deps: AppDependencies?

    // State
    var allVoices: [AVSpeechSynthesisVoice] = []
    var selectedLanguage: String? = nil
    var selectedVoiceID: String? = nil
    var isLoadingVoices: Bool = false
    var errorMessage: String? = nil

    func updateVoices() {
        self.allVoices = AVSpeechSynthesisVoice.speechVoices()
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

    var formValid: Bool { selectedLanguage != nil && selectedVoiceID != nil }

    // MARK: - Public API
    func attach(deps: AppDependencies) {
        self.deps = deps
    }

    func loadInitial() {
        self.updateVoices()

        // Prefill from repo or choose sensible defaults BEFORE first render
        if let cfg = try? deps?.ttsRepo.currentBy(kind: .apple) {
            selectedLanguage = cfg.language.isEmpty ? nil : baseLanguageCode(cfg.language)
            selectedVoiceID = cfg.voice.isEmpty ? nil : cfg.voice
        }

        // If nothing from repo, try system preferred
        if selectedLanguage == nil {
            if let preferred = Locale.preferredLanguages.first {
                let preferredBase = baseLanguageCode(preferred)
                if availableLanguages.contains(preferredBase) {
                    selectedLanguage = preferredBase
                } else {
                    selectedLanguage = availableLanguages.first
                }
            } else {
                selectedLanguage = availableLanguages.first
            }
        }

        coerceSelections()
        persistAll()
    }

    func refreshVoices() {
        isLoadingVoices = true
        errorMessage = nil

        self.updateVoices()
        self.coerceSelections()
        self.persistAll()
        self.isLoadingVoices = false
    }

    func onSelectLanguage(_ new: String?) {
        selectedLanguage = new
        coerceSelections()
        persistLanguage()
    }

    func onSelectVoice(_ id: String?) {
        selectedVoiceID = id
        persistVoice()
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
        switch v.quality { case .enhanced, .premium: break; default: return false }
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

        let candidateVoices: [AVSpeechSynthesisVoice] = allVoices
            .filter {
                v in baseLanguageCode(v.language) == selectedLanguage
                && (v.quality == .enhanced || v.quality == .premium)            }
            .sorted {
                $0.name < $1.name
            }

        selectedVoiceID = {
            if let id = selectedVoiceID, candidateVoices.contains(where: { $0.identifier == id }) { return id }
            return candidateVoices.first?.identifier
        }()

    }

    func persistAll() {
        _ = try? deps?.ttsRepo.update(kind: .apple, language: selectedLanguage, voice: selectedVoiceID, rate: nil, pitch: nil)
    }

    func persistLanguage() {
        _ = try? deps?.ttsRepo.update(kind: .apple, language: selectedLanguage, voice: "", rate: nil, pitch: nil)
    }

    func persistVoice() {
        _ = try? deps?.ttsRepo.update(kind: .apple, language: nil, voice: selectedVoiceID, rate: nil, pitch: nil)
    }
}
