//
//  WhisperSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import ComposableArchitecture
import Foundation
import SwiftUI

private struct SessionTaskKey: Equatable {
    var providerID: UUID?
    var phase: SessionPhase
}

private extension String {
    var whisperDisplayName: String {
        self
            .replacingOccurrences(of: "openai_whisper", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .capitalized
    }
}

struct WhisperSetupView: View {
    private var store: StoreOf<WhisperSelectionFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>

    init(store: StoreOf<WhisperSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: .stt) }
        let sessionState = sessionStateStore.withState { $0.sessionState(for: .stt) }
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
                if let model = store.selectedModel?.whisperDisplayName {
                    Text("This will remove \(formatBytes(store.installedSize)) used by \"\(model)\" from your device.")
                }
            }
            .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        if store.supportedModels.isEmpty {
            modelPreloader
        } else {
            modelSelection
        }
    }

    private var modelPreloader: some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text("Loading available models…")
                .foregroundStyle(.secondary)
            Button("Reload") {
                store.send(.refreshModelSupport)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .multilineTextAlignment(.center)
    }

    private var modelSelection: some View {
        let selectedModel = store.selectedModel ?? ""
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                let selectionBinding = Binding(
                    get: { store.selectedModel ?? "" },
                    set: { store.send(.selectModel($0.isEmpty ? nil : $0)) }
                )

                Picker("Model", selection: selectionBinding) {
                    if store.invalidSelection {
                        Text("\(selectedModel.whisperDisplayName) (Unavailable)").tag(selectedModel)
                    }
                    ForEach(store.supportedModels, id: \.self) { model in
                        let displayName =
                            model.whisperDisplayName + (model == store.defaultModel ? " (Recommended)" : "")
                        Text(displayName).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .disabled(store.isDownloading || store.provider == nil)

                Spacer(minLength: 8)

                Button {
                    store.send(.setDeleteConfirmation(true))
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Delete downloaded file for this model")
                .disabled(
                    (store.selectedModel?.isEmpty ?? true) ||
                        store.installedSize == 0 ||
                        store.isDownloading ||
                        store.provider == nil
                )
            }
            if store.invalidSelection, let model = store.selectedModel?.whisperDisplayName {
                Label {
                    Text("“\(model)” isn’t supported on this device. Please pick another model, then Refresh.")
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }
            if store.installedSize == 0 {
                modelDownloader
            }
            Divider()
                .padding(.vertical, 4)
            languageSelector
        }
    }

    private var languageSelector: some View {
        let binding = Binding(
            get: { store.selectedLanguageCode },
            set: { store.send(.selectLanguage($0)) }
        )

        return VStack(alignment: .leading, spacing: 8) {
            Picker("Language", selection: binding) {
                ForEach(store.languageOptions) { option in
                    Text(option.label).tag(option.code)
                }
            }
            .pickerStyle(.menu)
            .disabled(store.isDownloading || store.provider == nil)
            Text("Defaults to your system language. You can change it anytime.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var modelDownloader: some View {
        return VStack {
            if store.isDownloading {
                ProgressView(value: store.downloadFraction ?? 0) {
                    Text(store.statusText).monospaced()
                }
                if store.errorMessage == nil {
                    Text("Downloads continue only while the app is open")
                }
            } else {
                Button("Download") {
                    store.send(.downloadModel)
                }
                .buttonStyle(.borderedProminent)
                .disabled((store.selectedModel?.isEmpty ?? true) || store.provider == nil)
            }

            if let err = store.errorMessage {
                Text(err).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    var footerContent: some View {
        return SetupFooterView {
            SetupFooterText(
                "Explore the official guide with models, their memory needs, speed trade-offs, and language support — so you can pick the perfect fit."
            )
            SetupFooterLink(
                title: "OpenAI Whisper – models & languages",
                url: URL(
                    string:
                        "https://github.com/openai/whisper#available-models-and-languages"
                )!
            )
            SetupFooterText(
                "WhisperKit by Argmax lets you run Whisper models locally with optimized performance."
            )
            SetupFooterLink(
                title: "WhisperKit by Argmax",
                url: URL(string: "https://github.com/argmaxinc/WhisperKit")!
            )
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
