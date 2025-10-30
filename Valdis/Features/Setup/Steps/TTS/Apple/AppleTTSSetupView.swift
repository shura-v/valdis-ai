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
    @EnvironmentObject private var selection: SelectionContext
    private var store: StoreOf<TTSSelectionFeature>

    init(store: StoreOf<TTSSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        content
            .task(id: SelectionIdentity(selection: selection)) {
                let payload = await MainActor.run {
                    TTSSelectionFeature.InitialPayload(
                        instanceId: selection.tts?.instanceId,
                        provider: selection.ttsProvider.map(ProviderDescriptor.init(snapshot:)),
                        snapshot: selection.tts
                    )
                }

                await MainActor.run {
                    _ = store.send(.loadInitial(payload))
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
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
    }

    @ViewBuilder
    private var voiceSelection: some View {
        Group {
            if store.isBusy {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Text("Refreshing available voices…")
                        .foregroundStyle(.secondary)
                }
            } else if store.voicesForSelectedLanguage.isEmpty {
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
            }

            Button("Refresh Voices") {
                store.send(.refreshVoices(forceRefresh: true))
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

@MainActor
private struct SelectionIdentity: Equatable {
    var instanceId: UUID?
    var updatedAt: Date?
    var providerId: UUID?

    init(selection: SelectionContext) {
        instanceId = selection.tts?.instanceId
        updatedAt = selection.tts?.updatedAt
        providerId = selection.ttsProvider?.id
    }
}
