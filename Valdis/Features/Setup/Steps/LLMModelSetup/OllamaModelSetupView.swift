//
//  OllamaModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//

import SwiftUI

struct OllamaModelSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext
    @State var vm = LLMSetupViewModel()
    @State var selectedInstanceId: UUID? = nil
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupContainerTitle("Pick your model")
            self.form
            Spacer()
            self.footer
        }
    }

    var form: some View {
        StyledForm {
            Section {
                if vm.isLoading {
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
                } else if let errorMessage = vm.errorMessage {
                    Label(
                        "No response from Ollama. Maybe it’s chewing grass… 🦙🌱 \(errorMessage)",
                        systemImage: "xmark.octagon.fill"
                    ).foregroundColor(.red)
                    Button("Retry") {
                        Task { await refetch() }
                    }
                } else if vm.models.isEmpty {
                    Label(
                        "Try `ollama pull` and press Refresh.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    self.refreshButton
                } else {
                    Picker("Model", selection: $vm.selectedModel) {
                        if let missing = vm.missingPreviouslySelectedModel {
                            Text(missing).tag(missing)
                        }
                        ForEach(vm.models, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .disabled(vm.isLoading || selection.llmProvider == nil)
                    if vm.missingPreviouslySelectedModel == vm.selectedModel {
                        Label(
                            "“\(vm.selectedModel)” isn’t available on this Ollama host. Install it or pick another model, then Refresh.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                    self.refreshButton
                }
            }

        }
        .task(id: selection.llm?.resourceID) {
            vm.selectedModel = selection.llm?.resourceID ?? ""
            isValid = !vm.selectedModel.isEmpty
        }
        .task(id: selection.llmProvider?.id) {
            selectedInstanceId = selection.llmProvider?.id
            await refetch()
        }
        .onChange(of: vm.selectedModel) { _, newModelID in
            isValid = !vm.selectedModel.isEmpty
            if !newModelID.isEmpty, let kind = selection.llmProvider?.providerKind {
                guard let instanceId = selectedInstanceId else {
                    assertionFailure("OllamaModelSetupView: selectedInstanceId is nil when applying selection.")
                    return
                }
                Task {
                    await deps.applySelection(
                        capability: .llm,
                        providerKind: kind,
                        instanceId: instanceId,
                        resourceID: newModelID
                    )
                }
            }
        }
    }

    var refreshButton: some View {
        Button("Refresh list") {
            Task { await refetch() }
        }
        .disabled(vm.isLoading)
    }

    var footer: some View {
        SetupFooterView {
            SetupFooterText("Install models with Ollama:")
                .font(.footnote)
                .foregroundStyle(.secondary)
            SetupFooterText("ollama pull llama3")
                .font(.callout)
                .monospaced()
            SetupFooterText("Then come back and refresh the list.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            SetupFooterLink(
                title: "Models library",
                url: URL(string: "https://ollama.com/library")!
            )
        }
    }

    // MARK: - Actions
    @MainActor
    func refetch() async {
        if let provider = selection.llmProvider {
            await vm.fetchModels(
                deps: deps,
                kind: provider.providerKind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef
            )
        }
    }
}
