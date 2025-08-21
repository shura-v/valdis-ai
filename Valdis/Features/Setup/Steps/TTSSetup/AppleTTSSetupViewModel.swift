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

    @ObservationIgnored private var voicesTask: Task<Void, Never>? = nil

    // State
    var allVoices: [TTSVoice] = []
    var selectedLanguage: String? = nil
    var selectedVoiceID: String? = nil
    var isLoadingVoices: Bool = false
    var errorMessage: String? = nil

    @discardableResult
    func updateVoices() -> Task<Void, Never> {
        // Cancel any in-flight loading
        voicesTask?.cancel()

        let task = Task { @MainActor in
            self.errorMessage = nil
            self.isLoadingVoices = true
            defer { self.isLoadingVoices = false }

            guard let deps = self.deps,
                  let instanceId = self.instanceId,
                  let instance = deps.providerInstances.get(id: instanceId) else {
                self.allVoices = []
                return
            }

            let facade = deps.makeTTSFacade(for: instance)
            do {
                let voices = try await facade.listVoices()
                self.allVoices = voices
            } catch {
                self.allVoices = []
                self.errorMessage = error.localizedDescription
            }
        }

        voicesTask = task
        return task
    }

    // MARK: - Derived
    var availableLanguages: [String] {
        let bases = Set(allVoices.map { baseLanguageCode($0.language) })
        return Array(bases).sorted { localizedName(for: $0) < localizedName(for: $1) }
    }

    var voicesForSelectedLanguage: [TTSVoice] {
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
        errorMessage = nil

        // Start loading voices and wait for completion before prefill
        let task = updateVoices()

        Task { [weak self] in
            guard let self else { return }
            _ = await task.value

            await MainActor.run {
                // Prefill from RoleSelection (resourceID = language, params.voiceId = voice)
                if let deps = self.deps, let snap = deps.roleSelection.get(capability: .tts) {
                    let lang = snap.resourceID
                    self.selectedLanguage = lang.isEmpty ? nil : self.baseLanguageCode(lang)
                    if !snap.paramsJSON.isEmpty,
                       let params = try? JSONDecoder().decode(AppleTTSParams.self, from: snap.paramsJSON) {
                        self.selectedVoiceID = params.voiceId
                    }
                }

                if self.selectedLanguage == nil {
                    if let preferred = Locale.preferredLanguages.first {
                        let preferredBase = self.baseLanguageCode(preferred)
                        if self.availableLanguages.contains(preferredBase) {
                            self.selectedLanguage = preferredBase
                        } else if let first = self.availableLanguages.first {
                            self.selectedLanguage = first
                        }
                    } else if let first = self.availableLanguages.first {
                        self.selectedLanguage = first
                    }
                }

                self.coerceSelections()
                self.persistAll()
            }
        }
    }

    func refreshVoices() {
        errorMessage = nil
        let task = updateVoices()
        Task { [weak self] in
            guard let self else { return }
            _ = await task.value
            await MainActor.run {
                self.coerceSelections()
                self.persistAll()
            }
        }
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
        let lower = code.lowercased()
        if let dash = lower.firstIndex(of: "-") { return String(lower[..<dash]) }
        return lower
    }

    func localizedName(for languageCode: String) -> String {
        Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
    }

    func isEligibleVoice(_ v: TTSVoice) -> Bool {
        if let selectedLanguage {
            if baseLanguageCode(v.language) != selectedLanguage { return false }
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

        let candidateVoices: [TTSVoice] =
            allVoices
            .filter { v in baseLanguageCode(v.language) == selectedLanguage }
            .sorted { $0.name < $1.name }

        selectedVoiceID = {
            if let id = selectedVoiceID, candidateVoices.contains(where: { $0.id == id }) { return id }
            return candidateVoices.first?.id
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
