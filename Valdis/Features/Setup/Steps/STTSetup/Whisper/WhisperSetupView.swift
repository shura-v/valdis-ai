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
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>

    var body: some View {
        WithViewStore(
            capabilitySelectionStore.scope(state: \.stt, action: \.stt),
            observe: { $0 }
        ) { viewStore in
            SetupContainerView(title: "Speech recognition") {
                form(viewStore: viewStore)
                footer
            }
            .task(id: SelectionIdentity(selection: selection)) {
                let payload = await MainActor.run {
                    WhisperSelectionFeature.InitialPayload(
                        instanceId: selection.stt?.instanceId,
                        provider: STTProviderDescriptor(provider: selection.sttProvider),
                        snapshot: selection.stt
                    )
                }

                await MainActor.run {
                    _ = viewStore.send(.loadInitial(payload))
                }
            }
            .alert(
                "Delete model files?",
                isPresented: viewStore.binding(
                    get: \.showDeleteConfirmation,
                    send: WhisperSelectionFeature.Action.setDeleteConfirmation
                )
            ) {
                Button("Delete", role: .destructive) {
                    viewStore.send(.deleteModel)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let model = viewStore.selectedModel?.whisperDisplayName {
                    Text("This will remove \(formatBytes(viewStore.installedSize)) used by \"\(model)\" from your device.")
                }
            }
        }
    }

    @ViewBuilder
    private func form(
        viewStore: ViewStore<WhisperSelectionFeature.State, WhisperSelectionFeature.Action>
    ) -> some View {
        Form {
            if viewStore.supportedModels.isEmpty {
                modelPreloader(viewStore: viewStore)
            } else {
                modelSelection(viewStore: viewStore)
            }
        }
        .styledForm()
    }

    private func modelPreloader(
        viewStore: ViewStore<WhisperSelectionFeature.State, WhisperSelectionFeature.Action>
    ) -> some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text("Loading available models…")
                .foregroundStyle(.secondary)
            Button("Reload") {
                viewStore.send(.refreshModelSupport)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .multilineTextAlignment(.center)
    }

    private func modelSelection(
        viewStore: ViewStore<WhisperSelectionFeature.State, WhisperSelectionFeature.Action>
    ) -> some View {
        Section {
            let selectedModel = viewStore.selectedModel ?? ""
            HStack(alignment: .center) {
                Picker(
                    "Model",
                    selection: viewStore.binding(
                        get: { $0.selectedModel ?? "" },
                        send: { .selectModel($0.isEmpty ? nil : $0) }
                    )
                ) {
                    if viewStore.invalidSelection {
                        Text("\(selectedModel.whisperDisplayName) (Unavailable)").tag(selectedModel)
                    }
                    ForEach(viewStore.supportedModels, id: \.self) { model in
                        let displayName = model.whisperDisplayName + (model == viewStore.defaultModel ? " (Recommended)" : "")
                        Text(displayName).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .disabled(viewStore.isDownloading)

                Spacer(minLength: 8)

                Button {
                    viewStore.send(.setDeleteConfirmation(true))
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Delete downloaded file for this model")
                .disabled(
                    (viewStore.selectedModel?.isEmpty ?? true) ||
                        viewStore.installedSize == 0 ||
                        viewStore.isDownloading
                )
            }
            if viewStore.invalidSelection, let model = viewStore.selectedModel?.whisperDisplayName {
                Label {
                    Text("“\(model)” isn’t supported on this device. Please pick another model, then Refresh.")
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }
            if viewStore.installedSize == 0 {
                modelDownloader(viewStore: viewStore)
            }
        }
    }

    private func modelDownloader(
        viewStore: ViewStore<WhisperSelectionFeature.State, WhisperSelectionFeature.Action>
    ) -> some View {
        VStack {
            if viewStore.isDownloading {
                ProgressView(value: viewStore.downloadFraction ?? 0) {
                    Text(viewStore.statusText).monospaced()
                }
                if viewStore.errorMessage == nil {
                    Text("Downloads continue only while the app is open")
                }
            } else {
                Button("Download") {
                    viewStore.send(.downloadModel)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewStore.selectedModel?.isEmpty ?? true)
            }

            if let err = viewStore.errorMessage {
                Text(err).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var footer: some View {
        SetupFooterView {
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

private extension STTProviderDescriptor {
    init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(
            kind: provider.providerKind,
            baseURL: provider.baseURL,
            keychainRef: provider.keychainRef
        )
    }
}
