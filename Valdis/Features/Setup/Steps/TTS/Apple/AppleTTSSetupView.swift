//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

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

    init(store: StoreOf<TTSSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: .tts) }
        let sessionState = sessionStateStore.withState { $0.sessionState(for: .tts) }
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
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if !store.voicesForSelectedLanguage.isEmpty {
                languageSelection
            }
            voiceSelection
            if let error = store.error {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
    }

    private var languageSelection: some View {
        let langs: [String] = store.localizedLanguages

        let selectionBinding: Binding<String> = .init(
            get: { store.selectedLanguage ?? "" },
            set: { newValue in
                store.send(.selectLanguage(newValue.isEmpty ? nil : newValue))
            }
        )

        return Picker("Language", selection: selectionBinding) {
            ForEach(langs, id: \.self) { code in
                Text(store.state.languageLabel(for: code)).tag(code)
            }
        }
        .pickerStyle(.menu)
        .disabled(store.provider == nil)
    }

    @ViewBuilder
    private var voiceSelection: some View {
        Group {
            if store.voicesForSelectedLanguage.isEmpty {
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
                    ForEach(store.voicesForSelectedLanguage, id: \.id) { voice in
                        Text(voice.name).tag(voice.id)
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
