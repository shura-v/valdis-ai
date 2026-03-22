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
    @EnvironmentObject private var setupTabsStore: StoreOf<SetupTabsFeature>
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
            .alert(
                "Delete model files?",
                isPresented: Binding(
                    get: { store.showDeleteConfirmation },
                    set: { store.send(.setDeleteConfirmation($0)) }
                )
            ) {
                Button("Delete", role: .destructive) {
                    store.send(.deleteModel)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will remove \(formatBytes(store.installedSize)) used by \"\(store.modelDisplayName)\" from your device.")
            }
    }

    @ViewBuilder
    private var content: some View {
        if store.provider?.kind == .ttsKit {
            ttsKitContent
        } else {
            appleContent
        }
    }

    @ViewBuilder
    private var appleContent: some View {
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
    private var ttsKitContent: some View {
        Group {
            if let languageMessage = store.ttsKitUnsupportedLanguageMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Label(languageMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Button("Open language setting") {
                        setupTabsStore.send(.setSelected(.llm))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            ttsKitModelSelection
            if store.isModelInstalled == false || store.hasIncompleteDownload || store.isDownloading {
                ttsKitDownloadSection
            }
            if store.isModelInstalled {
                voiceSelection
            }
            if let error = store.error {
                Text(error)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var voiceSelection: some View {
        let pickerVoices = makePickerVoices(from: store.voicesForSelectedLanguage)

        Group {
            if pickerVoices.isEmpty {
                Text(store.provider?.kind == .ttsKit
                    ? "Download the model to unlock on-device voices."
                    : "No enhanced or premium voices installed. See info below.")
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline) {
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
                    .disabled(store.provider == nil || (store.isTtsKitProvider && store.isModelInstalled == false))
                    .task(id: voicePickerSelectionKey(for: pickerVoices)) {
                        guard let firstVoice = pickerVoices.first?.voice.id else { return }
                        guard pickerVoices.contains(where: { $0.voice.id == store.selectedVoiceID }) == false else { return }
                        await store.send(.selectVoice(firstVoice)).finish()
                    }

                    Spacer(minLength: 8)

                    Button(action: {
                        if store.provider?.kind == .ttsKit, store.isModelInstalled == false {
                            return
                        }
                        store.send(.refreshVoices)
                    }) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.provider == nil || (store.isTtsKitProvider && store.isModelInstalled == false))

                    if store.state.isBusy {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var ttsKitModelSelection: some View {
        HStack(alignment: .firstTextBaseline) {
            Picker(
                "Model",
                selection: Binding(
                    get: { store.selectedModelID ?? "" },
                    set: { store.send(.selectModel($0.isEmpty ? nil : $0)) }
                )
            ) {
                ForEach(store.supportedModels, id: \.rawValue) { model in
                    Text(model.displayName).tag(model.rawValue)
                }
            }
            .pickerStyle(.menu)
            .disabled(store.isDownloading || store.provider == nil)
            .task(id: modelPickerSelectionKey) {
                guard let firstModel = store.supportedModels.first?.rawValue else { return }
                guard store.supportedModels.contains(where: { $0.rawValue == store.selectedModelID }) == false else { return }
                await store.send(.selectModel(firstModel)).finish()
            }

            Spacer(minLength: 8)

            if store.isModelInstalled {
                Button {
                    store.send(.setDeleteConfirmation(true))
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Delete downloaded file for this model")
                .disabled(store.isDownloading || store.provider == nil)
            }
        }
    }

    @ViewBuilder
    private var ttsKitDownloadSection: some View {
        VStack {
        if store.isDownloading {
            ProgressView(value: store.downloadFraction ?? 0) {
                Text("Downloading \(store.percentText)").monospaced()
            }
            Text("Please keep this screen open while the model is downloading.")
                .foregroundStyle(.secondary)
            Button("Cancel download") {
                store.send(.cancelDownload)
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            Button(store.hasIncompleteDownload ? "Resume" : "Download") {
                store.send(.downloadModel)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.provider == nil)
        }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var modelStatusText: String {
        if store.isDownloading {
            return "Downloading..."
        }
        if store.isModelReady {
            return "Ready • \(formatBytes(store.installedSize))"
        }
        if store.isModelInstalled {
            return "Installed • \(formatBytes(store.installedSize))"
        }
        if store.hasIncompleteDownload {
            return "Partial download • \(formatBytes(store.installedSize))"
        }
        return "Not installed"
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func voicePickerSelectionKey(for voices: [ApplePickerVoice]) -> String {
        let voiceIDs = voices.map(\.voice.id).joined(separator: ",")
        return "\(store.provider?.id.uuidString ?? "nil")|\(store.selectedVoiceID ?? "")|\(voiceIDs)"
    }

    private var modelPickerSelectionKey: String {
        let modelIDs = store.supportedModels.map(\.rawValue).joined(separator: ",")
        return "\(store.provider?.id.uuidString ?? "nil")|\(store.selectedModelID ?? "")|\(modelIDs)"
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
