//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import AVFoundation
import Observation
import SwiftUI
import SwiftData



struct AppleTTSSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext

    @Binding var isValid: Bool

    @State private var vm = AppleTTSSetupVM()

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupContainerTitle("Assistant voice")

            self.form
            Spacer()
            self.footer
        }
    }

    var form: some View {
        StyledForm {
            if !vm.voicesForSelectedLanguage.isEmpty {
                languageSelection
            }
            voiceSelection
        }
        .onChange(of: vm.selectedLanguage) { isValid = vm.formValid }
        .onChange(of: vm.selectedVoiceID) { isValid = vm.formValid }
        .task(id: selection.tts?.resourceID) {
            await MainActor.run {
                let newLanguage = selection.tts?.resourceID
                guard vm.selectedLanguage != newLanguage else { return }
                vm.selectedLanguage = newLanguage
            }
        }
        .task(id: selection.tts?.instanceId) {
            await MainActor.run {
                let newInstanceId = selection.tts?.instanceId
                guard vm.instanceId != newInstanceId || vm.deps == nil else { return }

                vm.loadInitial(deps: deps, instanceId: newInstanceId)
                isValid = vm.formValid
            }
        }
    }
    
    var languageSelection: some View {
        Picker(
            "Language",
            selection: Binding(
                get: { vm.selectedLanguage ?? "" },
                set: { vm.onSelectLanguage($0.isEmpty ? nil : $0) }
            )
        ) {
            ForEach(vm.availableLanguages, id: \.self) { code in
                Text(vm.localizedName(for: code)).tag(code)
            }
        }
        .pickerStyle(.menu)
    }
    
    var voiceSelection: some View {
        Group {
            if vm.isLoadingVoices {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Text("Refreshing available voices…")
                        .foregroundStyle(.secondary)
                }
            } else if vm.voicesForSelectedLanguage.isEmpty {
                Text(
                    "No enhanced or premium voices installed. See info below."
                )
                .foregroundStyle(.secondary)
            } else {
                Picker(
                    "Voice",
                    selection: Binding(
                        get: { vm.selectedVoiceID ?? "" },
                        set: { vm.onSelectVoice($0.isEmpty ? nil : $0) }
                    )
                ) {
                    ForEach(vm.voicesForSelectedLanguage, id: \.id) { voice in
                        Text(voice.name).tag(voice.id)
                    }
                }
                .pickerStyle(.menu)
            }
            
            Button("Refresh Voices") {
                vm.refreshVoices()
            }
        }
    }

    var footer: some View {
        SetupFooterView {
            SetupFooterText(
                "To install or manage voices, go to Settings → Search for **Spoken Content**."
            )
            
            SetupFooterText("Note: Only Enhanced and Premium voices are supported. Siri voices are not supported.")

            #if os(macOS)
                Button("Open System Settings") {
                    if let url = URL(
                        string:
                            "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            #endif
        }
    }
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
    func updateVoices(forceRefresh: Bool = false) -> Task<Void, Never> {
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

            if forceRefresh {
                await AppleTTSProvider.invalidateVoiceCache()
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
        let task = updateVoices(forceRefresh: true)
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
