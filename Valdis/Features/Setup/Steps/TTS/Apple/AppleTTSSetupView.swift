//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import AVFoundation
import ComposableArchitecture
import Foundation
import SwiftUI

private struct SessionTaskKey: Equatable {
    var providerID: UUID?
    var phase: SessionPhase
}

struct AppleTTSSetupView: View {
    private var store: StoreOf<TTSSelectionFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    init(store: StoreOf<TTSSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: .tts) }
        let sessionState = sessionStateStore.withState { $0.sessionState(for: .tts) }
        let sharedLanguage = appSettingsStore.withState { $0.languageCode }
        let sessionTaskID = SessionTaskKey(
            providerID: sessionState?.provider?.id,
            phase: sessionState?.phase ?? .idle
        )

        return content
            .task {
                await store.send(.task).finish()
            }
            .task(id: capabilityEntry) {
                await store.send(.capabilityEntryUpdated(capabilityEntry)).finish()
            }
            .task(id: sessionTaskID) {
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

private struct ApplePickerVoice: Identifiable {
    let voice: TTSVoice

    var id: String { voice.id }

    var displayName: String { voice.name }
}

extension AppleTTSSetupView {
    private func makePickerVoices(from voices: [TTSVoice]) -> [ApplePickerVoice] {
        voices.map { voice in ApplePickerVoice(voice: voice) }
    }
}
