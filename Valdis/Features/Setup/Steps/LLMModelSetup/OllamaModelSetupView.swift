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
    let store: StoreOf<LLMSelectionFeature>

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            SetupContainerView(title: "Pick your model") {
                form(viewStore: viewStore)
                footer
            }
            .task(id: SelectionIdentity(selection: selection)) {
                let payload = await MainActor.run {
                    LLMSelectionFeature.InitialPayload(
                        instanceId: selection.llm?.instanceId,
                        provider: LLMProviderDescriptor(provider: selection.llmProvider),
                        snapshot: selection.llm
                    )
                }

                await MainActor.run {
                    _ = viewStore.send(.loadInitial(payload))
                }
            }
        }
    }

    @ViewBuilder
    private func form(viewStore: ViewStore<LLMSelectionFeature.State, LLMSelectionFeature.Action>) -> some View {
        Form {
            Section {
                if viewStore.isLoading {
                    loadingState
                } else if let errorMessage = viewStore.errorMessage {
                    errorState(viewStore: viewStore, message: errorMessage)
                } else if viewStore.models.isEmpty {
                    emptyState(viewStore: viewStore)
                } else {
                    modelPicker(viewStore: viewStore)
                    refreshButton(viewStore: viewStore)
                }
            }
        }
        .styledForm()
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

    private func errorState(
        viewStore: ViewStore<LLMSelectionFeature.State, LLMSelectionFeature.Action>,
        message: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                "No response from your llama. Maybe it’s chewing grass… 🦙🌱 \(message)",
                systemImage: "xmark.octagon.fill"
            )
            .foregroundColor(.red)

            Button("Retry") {
                viewStore.send(.refreshModels(forceRefresh: true))
            }
            .disabled(viewStore.isLoading)
        }
    }

    private func emptyState(
        viewStore: ViewStore<LLMSelectionFeature.State, LLMSelectionFeature.Action>
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                "Try `ollama pull` and press Refresh.",
                systemImage: "exclamationmark.triangle.fill"
            )
            refreshButton(viewStore: viewStore)
        }
    }

    private func modelPicker(
        viewStore: ViewStore<LLMSelectionFeature.State, LLMSelectionFeature.Action>
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(
                "Model",
                selection: viewStore.binding(
                    get: { $0.currentSelection },
                    send: { .selectModel($0.nonEmpty) }
                )
            ) {
                if let missing = viewStore.missingPreviouslySelectedModel {
                    Text(missing).tag(missing)
                }
                ForEach(viewStore.models, id: \.self) { model in
                    Text(model).tag(model)
                }
            }
            .disabled(viewStore.isLoading || selection.llmProvider == nil)

            if viewStore.missingPreviouslySelectedModel == viewStore.selectedModel {
                Label(
                    "“\(viewStore.currentSelection)” isn’t available on this Ollama host. Install it or pick another model, then Refresh.",
                    systemImage: "exclamationmark.triangle.fill"
                )
            }
        }
    }

    private func refreshButton(
        viewStore: ViewStore<LLMSelectionFeature.State, LLMSelectionFeature.Action>
    ) -> some View {
        Button("Refresh list") {
            viewStore.send(.refreshModels(forceRefresh: true))
        }
        .disabled(viewStore.isLoading)
    }

    private var footer: some View {
        SetupFooterView {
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

private extension LLMProviderDescriptor {
    init?(provider: ProviderInstance?) {
        guard let provider else { return nil }
        self.init(kind: provider.providerKind, baseURL: provider.baseURL, keychainRef: provider.keychainRef)
    }
}
