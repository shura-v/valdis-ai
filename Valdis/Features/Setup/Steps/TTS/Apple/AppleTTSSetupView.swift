//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct AppleTTSSetupView: View {
    private var store: StoreOf<TTSSelectionFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient

    init(store: StoreOf<TTSSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: .tts) }
        let sessionState = sessionStateStore.withState { $0.sessionState(for: .tts) }
        let sharedLanguage = appSettingsStore.withState { $0.languageCode }

        return content
            .task(id: capabilityEntry) {
                await store.send(.capabilityEntryUpdated(capabilityEntry)).finish()
            }
            .task(id: sessionState) {
                guard let sessionState else { return }
                await store.send(.sessionStateUpdated(sessionState)).finish()
            }
            .task(id: sharedLanguage) {
                await store.send(.sharedLanguageUpdated(sharedLanguage)).finish()
            }
    }

    @ViewBuilder
    private var content: some View {
        Group {
            voiceSelection
            if let mismatch = store.languageMismatchMessage {
                Label(mismatch, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            if let languageError = store.unsupportedLanguageError {
                Label(languageError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            if let error = store.error {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var voiceSelection: some View {
        let pickerVoices = makePickerVoices(from: store.voicesForSelectedLanguage)

        Group {
            if pickerVoices.isEmpty {
                Text(
                    "No enhanced or premium voices installed. See info below."
                )
                .foregroundStyle(.secondary)
            } else {
                Picker(
                    "Voice",
                    selection: Binding(
                        get: { store.selectedVoiceID ?? "" },
                        set: { store.send(.selectVoice($0.isEmpty ? nil : $0)) }
                    )
                ) {
                    ForEach(pickerVoices) { voice in
                        Text(voice.displayName).tag(voice.voice.id)
                    }
                }
                .pickerStyle(.menu)
                .disabled(store.provider == nil)
            }

            HStack {
                Button("Refresh Voices") {
                    store.send(.refreshVoices)
                }
                .disabled(store.provider == nil)

                if store.state.isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    var footerContent: some View {
        SetupFooterView {
            SetupFooterText(
                "To install or manage voices, go to Settings → **Spoken Content**."
            )

            SetupFooterText("Note: We recommend Enhanced and Premium voices. Siri voices are not supported.")
                .padding(.bottom, 4)

            #if os(macOS)
                Button("Open System Settings") {
                    Task { await systemSettingsClient.open(.spokenContent) }
                }
            #endif
        }
    }
}

private struct ApplePickerVoice: Identifiable {
    let voice: TTSVoice
    let disambiguationLabel: String?

    var id: String { voice.id }

    var displayName: String {
        guard let disambiguationLabel, disambiguationLabel.isEmpty == false else {
            return voice.name
        }
        return "\(voice.name) (\(disambiguationLabel))"
    }
}

extension AppleTTSSetupView {
    private func makePickerVoices(from voices: [TTSVoice]) -> [ApplePickerVoice] {
        let duplicateNames = Dictionary(grouping: voices, by: \.name)
            .filter { $0.value.count > 1 }
            .map(\.key)
        return voices.map { voice in
            let label = duplicateNames.contains(voice.name)
                ? AppLanguage.appleTTSDisambiguationLabel(for: voice.language)
                : nil
            return ApplePickerVoice(voice: voice, disambiguationLabel: label)
        }
    }
}
