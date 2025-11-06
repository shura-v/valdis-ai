//
//  OllamaModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//

import ComposableArchitecture
import SwiftUI

struct OllamaModelSetupView: View {
    private var store: StoreOf<LLMSelectionFeature>
    @Environment(\.setupSelectionClient) private var setupSelection
    @Environment(\.capabilitySessionsClient) private var capabilitySessions
    @State private var sessionState: SessionState?
    @State private var selectionRecord: RoleSelectionRecord?
    @State private var providerSnapshot: ProviderSnapshot?
    @State private var providerTask: Task<Void, Never>?

    init(store: StoreOf<LLMSelectionFeature>) {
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
        if store.isLoading {
            loadingState
        } else if let errorMessage = store.errorMessage {
            errorState(message: errorMessage)
        } else if store.models.isEmpty {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: 12) {
                modelPicker
                refreshButton
            }
        }
    }

    private var loadingState: some View {
        VStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.large)
            Text("Loading models…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowBackground(Color.clear)
    }

    private func errorState(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                "No response from your llama. Maybe it’s chewing grass… 🦙🌱 \(message)",
                systemImage: "xmark.octagon.fill"
            )
            .foregroundColor(.red)

            Button("Retry") {
                store.send(.refreshModels(forceRefresh: true))
            }
            .disabled(store.isLoading)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                "Try `ollama pull` and press Refresh.",
                systemImage: "exclamationmark.triangle.fill"
            )
            refreshButton
        }
    }

    private var modelPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(
                "Model",
                selection: Binding(
                    get: { store.currentSelection },
                    set: { store.send(.selectModel($0.nonEmpty)) }
                )
            ) {
                if let missing = store.missingPreviouslySelectedModel {
                    Text(missing).tag(missing)
                }
                ForEach(store.models, id: \.self) { model in
                    Text(model).tag(model)
                }
            }
            .disabled(store.isLoading || providerSnapshot == nil)

            if store.missingPreviouslySelectedModel == store.selectedModel {
                Label(
                    "“\(store.currentSelection)” isn’t available on this Ollama host. Install it or pick another model, then Refresh.",
                    systemImage: "exclamationmark.triangle.fill"
                )
            }
        }
    }

    private var refreshButton: some View {
        Button("Refresh list") {
            store.send(.refreshModels(forceRefresh: true))
        }
        .disabled(store.isLoading)
    }

    private func observeStreams() async {
        let selectionClient = setupSelection
        let capabilitySessions = capabilitySessions
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await observeSessionStream(capabilitySessions: capabilitySessions)
            }
            group.addTask {
                await observeLlmSelectionStream(selectionClient: selectionClient)
            }
        }
    }

    private func observeSessionStream(capabilitySessions: CapabilitySessionsClient) async {
        let stream = capabilitySessions.observe(.llm)
        for await state in stream {
            await MainActor.run {
                sessionState = state
            }
        }
    }

    private func observeLlmSelectionStream(selectionClient: SetupSelectionClient) async {
        let stream = await selectionClient.observe(.llm)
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
        let snapshot: RoleSelectionSnapshot<LLMParams>? = selectionRecord.flatMap { record in
            return RoleSelectionSnapshot(
                instanceId: record.instanceId,
                resourceID: record.resourceID,
                params: LLMParams.from(data: record.paramsJSON),
                updatedAt: record.updatedAt
            )
        }

        let payload = LLMSelectionFeature.InitialPayload(
            instanceId: providerSnapshot?.id ?? snapshot?.instanceId,
            provider: providerSnapshot,
            snapshot: snapshot
        )
        _ = store.send(.loadInitial(payload))
    }

    var footerContent: some View {
        Group {
            SetupFooterText("Install models with Ollama:")
                .foregroundStyle(.secondary)
            SetupFooterText("ollama pull llama3")
                .font(.callout)
                .monospaced()
            SetupFooterText("Then come back and refresh the list.")
                .foregroundStyle(.secondary)
            SetupFooterLink(
                title: "Models library",
                url: URL(string: "https://ollama.com/library")!
            )
        }
    }
}
