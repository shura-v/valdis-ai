//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import AVFoundation
import Observation
import SwiftUI

struct AppleTTSSetupView: View {
    @EnvironmentObject private var deps: AppDependencies

    @State private var selectedLanguage: String? = nil
    @State private var selectedVoiceID: String? = nil
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    @State private var allVoices: [AVSpeechSynthesisVoice] =
        AVSpeechSynthesisVoice.speechVoices()

    private func baseLanguageCode(_ code: String) -> String {
        // e.g. "en-US" → "en", "pt-PT" → "pt"
        if let dash = code.firstIndex(of: "-") {
            return String(code[..<dash])
        }
        return code
    }

    private var availableLanguages: [String] {
        let bases = Set(allVoices.map { baseLanguageCode($0.language) })
        return Array(bases).sorted {
            localizedName(for: $0) < localizedName(for: $1)
        }
    }

    private func isEligibleVoice(_ v: AVSpeechSynthesisVoice) -> Bool {
        // Language filter: if a language is selected, keep only voices with matching base code
        if let selectedLanguage {
            let base = baseLanguageCode(v.language)
            if base != selectedLanguage { return false }
        }
        // Quality filter: only Enhanced or Premium
        switch v.quality {
        case .enhanced, .premium:
            break
        default:
            return false
        }
        return true
    }

    private var voicesForSelectedLanguage: [AVSpeechSynthesisVoice] {
        allVoices
            .filter { voice in isEligibleVoice(voice) }
            .sorted { $0.name < $1.name }
    }

    private func localizedName(for languageCode: String) -> String {
        Locale.current.localizedString(forLanguageCode: languageCode)
            ?? languageCode
    }

    private func qualityLabel(_ quality: AVSpeechSynthesisVoiceQuality)
        -> String
    {
        switch quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }

    private var isLanguageReady: Bool {
        let hasLanguage =
            selectedLanguage != nil
            && availableLanguages.contains(selectedLanguage!)
        return hasLanguage
    }

    private var isVoiceReady: Bool {
        let ids = voicesForSelectedLanguage.map(\.identifier)
        return !ids.isEmpty && selectedVoiceID != nil
            && ids.contains(selectedVoiceID!)
    }

    var body: some View {
        SetupContainerView {
            Text("Assistant voice")
                .font(.largeTitle).bold().padding(.top, 24)

            self.form
            Spacer()
            self.footer
        }
    }
    
    var form: some View {
        StyledForm {
            Picker(
                "Language",
                selection: Binding(
                    get: { selectedLanguage ?? "" },
                    set: { selectedLanguage = $0.isEmpty ? nil : $0 }
                )
            ) {
                ForEach(availableLanguages, id: \.self) { code in
                    Text(localizedName(for: code)).tag(code)
                }
            }
            .pickerStyle(.menu)

            if voicesForSelectedLanguage.isEmpty {
                Text(
                    "No enhanced or premium voices installed for this language. Click below to install. Siri voices are not supported."
                )
                .foregroundStyle(.secondary)
            } else if !isVoiceReady {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Voice")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Preparing available voices…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Picker(
                    "Voice",
                    selection: Binding(
                        get: { selectedVoiceID ?? "" },
                        set: { selectedVoiceID = $0.isEmpty ? nil : $0 }
                    )
                ) {
                    ForEach(voicesForSelectedLanguage, id: \.identifier) {
                        v in
                        Text("\(v.name) (\(qualityLabel(v.quality)))")
                            .tag(v.identifier)
                    }
                }
                .pickerStyle(.menu)
                .disabled(voicesForSelectedLanguage.isEmpty)
            }

            Button("Refresh Voices") {
                allVoices = AVSpeechSynthesisVoice.speechVoices()
                if let selectedLanguage = selectedLanguage,
                    !availableLanguages.contains(selectedLanguage)
                {
                    self.selectedLanguage = nil
                }
                if let selectedVoiceID = selectedVoiceID {
                    let validVoiceIDs = voicesForSelectedLanguage.map(
                        \.identifier
                    )
                    if !validVoiceIDs.contains(selectedVoiceID) {
                        self.selectedVoiceID = nil
                    }
                }
                isValid =
                    self.selectedLanguage != nil
                    && self.selectedVoiceID != nil
            }
        }
        .onChange(of: selectedLanguage) {
            // Keep selection valid but don't render pickers until flags are true
            if !voicesForSelectedLanguage.contains(where: {
                $0.identifier == (selectedVoiceID ?? "")
            }) {
                selectedVoiceID =
                    voicesForSelectedLanguage.first?.identifier ?? nil
            }
            isValid = selectedLanguage != nil && selectedVoiceID != nil
            _ = try? deps.ttsRepo.update(
                kind: .apple,
                language: selectedLanguage,
                voice: nil,
                rate: nil,
                pitch: nil
            )
        }
        .onChange(of: selectedVoiceID) {
            isValid = selectedLanguage != nil && selectedVoiceID != nil
            _ = try? deps.ttsRepo.update(
                kind: .apple,
                language: nil,
                voice: selectedVoiceID,
                rate: nil,
                pitch: nil
            )
        }
        .task {
            // Prefill from repo or choose sensible defaults BEFORE first render
            if let cfg = try? deps.ttsRepo.current(kind: .apple) {
                selectedLanguage =
                    cfg.language.isEmpty
                    ? (availableLanguages.first ?? nil)
                    : baseLanguageCode(cfg.language)
                if !cfg.voice.isEmpty {
                    selectedVoiceID = cfg.voice
                } else {
                    selectedVoiceID =
                        voicesForSelectedLanguage.first?.identifier ?? nil
                }
            } else {
                // Try to use system preferred language if possible
                if let preferred = Locale.preferredLanguages.first {
                    let preferredBase = baseLanguageCode(preferred)
                    if availableLanguages.contains(preferredBase) {
                        selectedLanguage = preferredBase
                    } else {
                        selectedLanguage = availableLanguages.first ?? nil
                    }
                } else {
                    selectedLanguage = availableLanguages.first ?? nil
                }
                selectedVoiceID =
                    voicesForSelectedLanguage.first?.identifier ?? nil
            }
            isValid = selectedLanguage != nil && selectedVoiceID != nil
        }

    }
    
    var footer: some View {
        SetupFooterView {
            #if os(macOS)
                Text(
                    "To install or manage voices, open **System Voice** in System Settings."
                )
                .padding(.bottom, 8)

                Button("Open System Settings") {
                    if let url = URL(
                        string:
                            "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            #else
                Text(
                    "To install or manage voices, search **Voices** in System Settings."
                )
            #endif

        }
    }

}
