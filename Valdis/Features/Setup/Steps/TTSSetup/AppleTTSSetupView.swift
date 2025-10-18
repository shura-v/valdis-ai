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
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>

    var body: some View {
        WithViewStore(
            capabilitySelectionStore.scope(state: \.tts, action: \.tts),
            observe: { $0 }
        ) { viewStore in
            SetupContainerView(title: "Assistant voice") {
                form(viewStore: viewStore)
                footer
            }
            .task(id: SelectionIdentity(selection: selection)) {
                let payload = await MainActor.run {
                    TTSSelectionFeature.InitialPayload(
                        instanceId: selection.tts?.instanceId,
                        provider: TTSProviderDescriptor(provider: selection.ttsProvider),
                        snapshot: selection.tts
                    )
                }

                await MainActor.run {
                    _ = viewStore.send(.loadInitial(payload))
                }
            }
        }
    }

    @ViewBuilder
    private func form(viewStore: ViewStore<TTSSelectionFeature.State, TTSSelectionFeature.Action>) -> some View {
        Form {
            if !viewStore.voicesForSelectedLanguage.isEmpty {
                languageSelection(viewStore: viewStore)
            }
            voiceSelection(viewStore: viewStore)
            if let error = viewStore.error {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .styledForm()
    }

    private func languageSelection(
        viewStore: ViewStore<TTSSelectionFeature.State, TTSSelectionFeature.Action>
    ) -> some View {
        Picker(
            "Language",
            selection: viewStore.binding(
                get: { $0.selectedLanguage ?? "" },
                send: { .selectLanguage($0.isEmpty ? nil : $0) }
            )
        ) {
            ForEach(viewStore.localizedLanguages, id: \.self) { code in
                Text(viewStore.state.languageLabel(for: code)).tag(code)
            }
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private func voiceSelection(
        viewStore: ViewStore<TTSSelectionFeature.State, TTSSelectionFeature.Action>
    ) -> some View {
        Group {
            if viewStore.isBusy {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Text("Refreshing available voices…")
                        .foregroundStyle(.secondary)
                }
            } else if viewStore.voicesForSelectedLanguage.isEmpty {
                Text(
                    "No enhanced or premium voices installed. See info below."
                )
                .foregroundStyle(.secondary)
            } else {
                Picker(
                    "Voice",
                    selection: viewStore.binding(
                        get: { $0.selectedVoiceID ?? "" },
                        send: { .selectVoice($0.isEmpty ? nil : $0) }
                    )
                ) {
                    ForEach(viewStore.voicesForSelectedLanguage, id: \.id) { voice in
                        Text(voice.name).tag(voice.id)
                    }
                }
                .pickerStyle(.menu)
            }

            Button("Refresh Voices") {
                viewStore.send(.refreshVoices(forceRefresh: true))
            }
        }
    }

    private var footer: some View {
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

extension TTSProviderDescriptor {
    fileprivate init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(kind: provider.providerKind, baseURL: provider.baseURL, keychainRef: provider.keychainRef)
    }
}
