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

    @Binding var isValid: Bool

    @StateObject private var storeHolder: SetupTTSStoreHolder

    init(deps: AppDependencies, isValid: Binding<Bool>) {
        self._isValid = isValid
        _storeHolder = StateObject(wrappedValue: SetupTTSStoreHolder(deps: deps))
    }

    var body: some View {
        WithViewStore(storeHolder.store, observe: { $0 }) { viewStore in
            SetupContainerView(title: "Assistant voice") {
                form(viewStore: viewStore)
                footer
            }
            .task(id: selection.tts?.updatedAt) {
                await MainActor.run {
                    sendSelectionUpdate(viewStore: viewStore)
                }
            }
            .task(id: selection.ttsProvider?.id) {
                await MainActor.run {
                    sendSelectionUpdate(viewStore: viewStore)
                }
            }
            .onAppear {
                sendSelectionUpdate(viewStore: viewStore)
                viewStore.send(.onAppear)
            }
        }
    }

    private func form(viewStore: ViewStore<SetupTTSFeature.State, SetupTTSFeature.Action>) -> some View {
        let selectedLanguage = selection.tts?.resourceID.nonEmpty
        let selectedVoiceID = selection.tts?.params?.voiceId?.nonEmpty
        let languages = viewStore.availableLanguages
        let voices = viewStore.voices(for: selectedLanguage)

        return Form {
            if let error = viewStore.error {
                Text(error)
                    .foregroundStyle(.red)
            }

            if !languages.isEmpty {
                Picker(
                    "Language",
                    selection: Binding(
                        get: { selectedLanguage ?? "" },
                        set: { newValue in
                            viewStore.send(.selectLanguage(newValue.nonEmpty))
                        }
                    )
                ) {
                    ForEach(languages, id: \.self) { code in
                        Text(localizedLanguageName(code)).tag(code)
                    }
                }
                .pickerStyle(.menu)
            }

            Group {
                if viewStore.isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                        Text("Refreshing available voices…")
                            .foregroundStyle(.secondary)
                    }
                } else if voices.isEmpty {
                    Text(
                        "No enhanced or premium voices installed. See info below."
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Picker(
                        "Voice",
                        selection: Binding(
                            get: { selectedVoiceID ?? "" },
                            set: { newValue in
                                viewStore.send(.selectVoice(newValue.nonEmpty))
                            }
                        )
                    ) {
                        ForEach(voices, id: \.id) { voice in
                            Text(voice.name).tag(voice.id)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Button("Refresh Voices") {
                    viewStore.send(.refreshTapped)
                }
                .disabled(viewStore.isBusy)
            }
        }
        .styledForm()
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

    @MainActor
    private func sendSelectionUpdate(viewStore: ViewStore<SetupTTSFeature.State, SetupTTSFeature.Action>) {
        let snapshot = selection.tts
        let providerId = selection.ttsProvider?.id
        viewStore.send(.selectionUpdated(providerId: providerId))
        isValid = Self.isSelectionValid(snapshot)
    }

    private static func isSelectionValid(_ snapshot: RoleSelectionSnapshot<TTSParams>?) -> Bool {
        guard let snapshot else { return false }
        let hasLanguage = !snapshot.resourceID.isEmpty
        let hasVoice = !(snapshot.params?.voiceId?.isEmpty ?? true)
        return hasLanguage && hasVoice
    }

    private func localizedLanguageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

private final class SetupTTSStoreHolder: ObservableObject {
    let store: StoreOf<SetupTTSFeature>

    init(deps: AppDependencies) {
        store = Store(initialState: SetupTTSFeature.State()) {
            SetupTTSFeature()
        } withDependencies: {
            $0.workflowRuntime = .live(runtime: deps.workflowRuntime)
        }
    }
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}
