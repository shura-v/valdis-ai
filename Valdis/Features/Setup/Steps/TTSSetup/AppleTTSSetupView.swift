//
//  AppleTTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import ComposableArchitecture
import Foundation
import SwiftData
import SwiftUI

struct AppleTTSSetupView: View {
    @Binding var isValid: Bool

    @StateObject private var storeHolder: SetupTTSStoreHolder

    @Query(
        filter: #Predicate<RoleSelection> { $0.capabilityRaw == __ttsCapabilityRaw },
        sort: [SortDescriptor(\.updatedAt, order: .reverse)]
    )
    private var ttsSelections: [RoleSelection]

    @Query(
        filter: #Predicate<ProviderInstance> {
            $0.capabilityRaw == __ttsCapabilityRaw && $0.providerKindRaw == __appleProviderRaw
        },
        sort: [SortDescriptor(\.updatedAt, order: .reverse)]
    )
    private var appleProviders: [ProviderInstance]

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
            .onAppear {
                sendSelectionUpdate(viewStore: viewStore)
                viewStore.send(.onAppear)
            }
            .onChange(of: currentProviderId) { _ in
                sendSelectionUpdate(viewStore: viewStore)
            }
            .onChange(of: currentSelectionUpdatedAt) { _ in
                sendSelectionUpdate(viewStore: viewStore)
            }
        }
    }

    private func form(viewStore: ViewStore<SetupTTSFeature.State, SetupTTSFeature.Action>) -> some View {
        let selectedLanguage = self.selectedLanguage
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
                        get: { self.selectedLanguage ?? "" },
                        set: { newValue in
                            let normalized = newValue.isEmpty ? nil : newValue
                            viewStore.send(.selectLanguage(normalized))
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
                            get: { self.selectedVoiceID ?? "" },
                            set: { newValue in
                                let normalized = newValue.isEmpty ? nil : newValue
                                viewStore.send(.selectVoice(normalized))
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
        viewStore.send(.selectionUpdated(providerId: currentProviderId))
        isValid = Self.isSelectionValid(currentSelection)
    }

    private static func isSelectionValid(_ selection: RoleSelection?) -> Bool {
        guard let selection else { return false }
        let hasLanguage = !selection.resourceID.isEmpty
        let voiceId = selection.decodeParams(TTSParams.self)?.voiceId ?? ""
        let hasVoice = !voiceId.isEmpty
        return hasLanguage && hasVoice
    }

    private func localizedLanguageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private var currentSelection: RoleSelection? {
        for selection in ttsSelections {
            if appleProviders.contains(where: { $0.id == selection.instanceId }) {
                return selection
            }
        }
        return nil
    }

    private var currentProviderId: UUID? {
        currentSelection?.instanceId
    }

    private var currentSelectionUpdatedAt: Date? {
        currentSelection?.updatedAt
    }

    private var selectedLanguage: String? {
        guard let selection = currentSelection else { return nil }
        return selection.resourceID.isEmpty ? nil : selection.resourceID
    }

    private var selectedVoiceID: String? {
        guard let params = currentSelection?.decodeParams(TTSParams.self) else { return nil }
        guard let voiceId = params.voiceId, !voiceId.isEmpty else { return nil }
        return voiceId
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

private let __ttsCapabilityRaw = Capability.tts.rawValue
private let __appleProviderRaw = ProviderKind.apple.rawValue
