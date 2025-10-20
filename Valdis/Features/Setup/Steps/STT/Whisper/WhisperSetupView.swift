//
//  WhisperSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import ComposableArchitecture
import Foundation
import SwiftUI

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
    @EnvironmentObject private var selection: SelectionContext
    @Perception.Bindable private var store: StoreOf<WhisperSelectionFeature>

    init(store: StoreOf<WhisperSelectionFeature>) {
        self._store = Perception.Bindable(store)
    }

    var body: some View {
        content
            .task(id: SelectionIdentity(selection: selection)) {
                let payload = await MainActor.run {
                    WhisperSelectionFeature.InitialPayload(
                        instanceId: selection.stt?.instanceId,
                        provider: ProviderDescriptor(provider: selection.sttProvider),
                        snapshot: selection.stt
                    )
                }

                await MainActor.run {
                    store.send(.loadInitial(payload))
                }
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
                Picker(
                    "Model",
                    selection: Binding(
                        get: { store.selectedModel ?? "" },
                        set: { store.send(.selectModel($0.isEmpty ? nil : $0)) }
                    )
                ) {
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
                .disabled(store.isDownloading)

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
                        store.isDownloading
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
        }
    }

    private var modelDownloader: some View {
        VStack {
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
                .disabled(store.selectedModel?.isEmpty ?? true)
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
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

@MainActor
private struct SelectionIdentity: Equatable {
    var instanceId: UUID?
    var updatedAt: Date?
    var providerId: UUID?

    init(selection: SelectionContext) {
        instanceId = selection.stt?.instanceId
        updatedAt = selection.stt?.updatedAt
        providerId = selection.sttProvider?.id
    }
}
