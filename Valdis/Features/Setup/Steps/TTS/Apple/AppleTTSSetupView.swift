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
    @Environment(\.setupSelectionClient) private var setupSelection
    @Environment(\.capabilitySessionsClient) private var capabilitySessions
    @State private var sessionState: SessionState?
    @State private var selectionRecord: RoleSelectionRecord?
    @State private var providerSnapshot: ProviderSnapshot?
    @State private var providerTask: Task<Void, Never>?

    init(store: StoreOf<TTSSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        content
            .task {
                await observeStreams()
            }
            .onDisappear {
                providerTask?.cancel()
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
        .disabled(providerSnapshot == nil)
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
                .disabled(providerSnapshot == nil)
            }

            Button("Refresh Voices") {
                store.send(.refreshVoices(forceRefresh: true))
            }
            .disabled(providerSnapshot == nil)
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

extension AppleTTSSetupView {
    private func observeStreams() async {
        let selectionClient = setupSelection
        let capabilitySessions = capabilitySessions
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await observeSessionStream(capabilitySessions: capabilitySessions)
            }
            group.addTask {
                await observeTtsSelectionStream(selectionClient: selectionClient)
            }
        }
    }

    private func observeSessionStream(capabilitySessions: CapabilitySessionsClient) async {
        let stream = capabilitySessions.observe(.tts)
        for await state in stream {
            await MainActor.run {
                sessionState = state
            }
        }
    }

    private func observeTtsSelectionStream(selectionClient: SetupSelectionClient) async {
        let stream = await selectionClient.observe(.tts)
        for await record in stream {
            await MainActor.run {
                let previousRecord = selectionRecord
                selectionRecord = record

                if let record {
                    if providerSnapshot?.id != record.instanceId {
                        providerSnapshot = nil
                        providerTask?.cancel()
                        let instanceId = record.instanceId
                        providerTask = Task {
                            let snapshot = await selectionClient.providerSnapshot(instanceId)
                            await MainActor.run {
                                if selectionRecord?.instanceId == instanceId {
                                    providerSnapshot = snapshot
                                    applyCurrentPayload()
                                }
                            }
                        }
                    }
                } else {
                    providerTask?.cancel()
                    providerSnapshot = nil
                }

                if previousRecord != record || previousRecord == nil {
                    applyCurrentPayload()
                }
            }
        }
    }

    @MainActor
    private func applyCurrentPayload() {
        let snapshot: RoleSelectionSnapshot<TTSParams>? = selectionRecord.flatMap { record in
            return RoleSelectionSnapshot(
                instanceId: record.instanceId,
                resourceID: record.resourceID,
                params: TTSParams.from(data: record.paramsJSON),
                updatedAt: record.updatedAt
            )
        }

        let payload = TTSSelectionFeature.InitialPayload(
            instanceId: providerSnapshot?.id ?? snapshot?.instanceId,
            provider: providerSnapshot,
            snapshot: snapshot
        )
        _ = store.send(.loadInitial(payload))
    }
}
