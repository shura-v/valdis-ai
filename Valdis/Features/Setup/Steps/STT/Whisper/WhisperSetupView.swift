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
    private var store: StoreOf<WhisperSelectionFeature>
    @Environment(\.setupSelectionClient) private var setupSelection
    @Environment(\.capabilitySessionsClient) private var capabilitySessions
    @State private var sessionState: SessionState?
    @State private var selectionRecord: RoleSelectionRecord?
    @State private var providerSnapshot: ProviderSnapshot?
    @State private var providerTask: Task<Void, Never>?

    init(store: StoreOf<WhisperSelectionFeature>) {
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
        let providerAvailable = providerSnapshot != nil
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
                .disabled(store.isDownloading || providerAvailable == false)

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
                        providerAvailable == false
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
        let providerAvailable = providerSnapshot != nil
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
                .disabled((store.selectedModel?.isEmpty ?? true) || providerAvailable == false)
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

extension WhisperSetupView {
    private func observeStreams() async {
        let selectionClient = setupSelection
        let capabilitySessions = capabilitySessions
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await observeSessionStream(capabilitySessions: capabilitySessions)
            }
            group.addTask {
                await observeSttSelectionStream(selectionClient: selectionClient)
            }
        }
    }

    private func observeSessionStream(capabilitySessions: CapabilitySessionsClient) async {
        let stream = capabilitySessions.observe(.stt)
        for await state in stream {
            await MainActor.run {
                sessionState = state
            }
        }
    }

    private func observeSttSelectionStream(selectionClient: SetupSelectionClient) async {
        let stream = await selectionClient.observe(.stt)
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
        let snapshot: RoleSelectionSnapshot<STTParams>? = selectionRecord.flatMap { record in
            return RoleSelectionSnapshot(
                instanceId: record.instanceId,
                resourceID: record.resourceID,
                params: STTParams.from(data: record.paramsJSON),
                updatedAt: record.updatedAt
            )
        }

        let payload = WhisperSelectionFeature.InitialPayload(
            instanceId: providerSnapshot?.id ?? snapshot?.instanceId,
            provider: providerSnapshot,
            snapshot: snapshot
        )
        _ = store.send(.loadInitial(payload))
    }
}
