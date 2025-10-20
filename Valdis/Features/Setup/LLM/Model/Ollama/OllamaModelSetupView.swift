//
//  OllamaModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//

import ComposableArchitecture
import SwiftUI

struct OllamaModelSetupView: View {
    @EnvironmentObject private var selection: SelectionContext
    @Perception.Bindable private var store: StoreOf<LLMSelectionFeature>

    init(store: StoreOf<LLMSelectionFeature>) {
        self._store = Perception.Bindable(store)
    }

    var body: some View {
        content
            .task(id: SelectionIdentity(selection: selection)) {
                let payload = await MainActor.run {
                    LLMSelectionFeature.InitialPayload(
                        instanceId: selection.llm?.instanceId,
                        provider: ProviderDescriptor(provider: selection.llmProvider),
                        snapshot: selection.llm
                    )
                }

                await MainActor.run {
                    store.send(.loadInitial(payload))
                }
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
            .disabled(store.isLoading || selection.llmProvider == nil)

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
@MainActor
private struct SelectionIdentity: Equatable {
    var instanceId: UUID?
    var providerId: UUID?
    var updatedAt: Date?

    init(selection: SelectionContext) {
        instanceId = selection.llm?.instanceId
        providerId = selection.llmProvider?.id
        updatedAt = selection.llm?.updatedAt
    }
}
