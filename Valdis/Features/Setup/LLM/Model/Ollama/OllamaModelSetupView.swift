//
//  OllamaModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//

import ComposableArchitecture
import SwiftUI

private struct SessionTaskKey: Equatable {
    var providerID: UUID?
    var phase: SessionPhase
    var inventoryIDs: [String]
}

struct OllamaModelSetupView: View {
    private var store: StoreOf<LLMSelectionFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>

    init(store: StoreOf<LLMSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: .llm) }
        let sessionState = sessionStateStore.withState { $0.sessionState(for: .llm) }
        let sessionTaskID = SessionTaskKey(
            providerID: sessionState?.provider?.id,
            phase: sessionState?.phase ?? .idle,
            inventoryIDs: sessionState?.inventory.map(\.id) ?? []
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
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = store.errorMessage {
            errorState(message: errorMessage)
        } else if store.models.isEmpty {
            if store.isLoading {
                loadingState
            } else {
                emptyState
            }
        } else {
            Group {
                modelPicker
                if store.showsContextControls {
                    contextLengthControl
                }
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
                ForEach(store.models, id: \.id) { model in
                    Text(model.displayName).tag(model.id)
                }
            }
            .disabled(store.isLoading || store.provider == nil)

            if store.missingPreviouslySelectedModel == store.selectedModel {
                Label(
                    "“\(store.currentSelection)” isn’t available on this Ollama host. Install it or pick another model, then Refresh.",
                    systemImage: "exclamationmark.triangle.fill"
                )
            }
        }
    }

    private var refreshButton: some View {
        HStack(spacing: 8) {
            Button("Refresh list") {
                store.send(.refreshModels(forceRefresh: true))
            }

            if store.isLoading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            }
        }
    }

    private var contextLengthControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Context length")
                Spacer()
                Text(store.contextLengthDisplay)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: Binding(
                    get: { Double(store.contextSliderValue) },
                    set: { store.send(.updateContextWindowTokens(Int($0.rounded()))) }
                ),
                in: Double(LLMSelectionFeature.State.minContextWindowTokens)
                    ... Double(LLMSelectionFeature.State.maxContextWindowTokens),
                step: Double(LLMSelectionFeature.State.contextWindowStep),
                onEditingChanged: { isEditing in
                    if !isEditing {
                        store.send(.commitContextWindowTokens)
                    }
                }
            )
            .disabled(!store.isContextSliderEnabled)

            Text("Applies to Ollama's num_ctx.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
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
