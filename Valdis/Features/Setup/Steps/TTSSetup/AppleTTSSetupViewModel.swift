//
//  AppleTTSSetupVM.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import Foundation
import Observation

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
            errorMessage = nil
            isLoadingVoices = true
            defer { isLoadingVoices = false }

            guard let deps = self.deps else {
                allVoices = []
                return
            }

            let facade = await deps.makeTTSFacade(kind: .apple)
            do {
                let voices = try await facade.listVoices()
                allVoices = voices
            } catch {
                allVoices = []
                errorMessage = error.localizedDescription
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

        Task {
            _ = await task.value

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
            await persistAll()
        }
    }

    func refreshVoices() {
        errorMessage = nil
        let task = updateVoices()
        Task {
            _ = await task.value
            coerceSelections()
            await persistAll()
        }
    }

    func onSelectLanguage(_ new: String?) {
        Task {
            selectedLanguage = new
            coerceSelections()
            await persistLanguage()
        }
    }

    func onSelectVoice(_ id: String?) {
        if let voice = id {
            Task {
                selectedVoiceID = voice
                await persistVoice()
            }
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

    func persistAll() async {
        guard let deps, let instanceId else {
            assertionFailure("AppleTTSSetupVM.persistAll called before attach(deps:instanceId:)")
            return
        }
        await deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: instanceId,
            resourceID: selectedLanguage,
            params: TTSParams(voiceId: selectedVoiceID),
            clearParams: false
        )
    }

    func persistLanguage() async {
        guard let deps, let instanceId else {
            assertionFailure("AppleTTSSetupVM.persistLanguage called before attach(deps:instanceId:)")
            return
        }
        await deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: instanceId,
            resourceID: selectedLanguage,
            params: Optional<TTSParams>.none,
            clearParams: true
        )
    }

    func persistVoice() async {
        guard let deps, let instanceId else {
            assertionFailure("AppleTTSSetupVM.persistVoice called before attach(deps:instanceId:)")
            return
        }
        await deps.applySelection(
            capability: .tts,
            providerKind: .apple,
            instanceId: instanceId,
            resourceID: nil,  // keep current language as resource
            params: TTSParams(voiceId: selectedVoiceID),
            clearParams: false
        )
    }
}
