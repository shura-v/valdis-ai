//
//  LLMModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct LLMModelSetupView: View {
    @Binding var isValid: Bool

    @EnvironmentObject private var deps: AppDependencies
    @State private var vm = LLMSetupViewModel()

    let kind: ProviderKind

    init(isValid: Binding<Bool>, kind: ProviderKind) {
        self._isValid = isValid
        self.kind = kind
    }

    func refetch() {
        Task { await vm.fetchModels(deps: deps, kind: kind) }
    }

    var body: some View {
        SetupContainerView {
            Text("Pick your model")
                .font(.largeTitle).bold().padding(.top, 24)
            self.form
            Spacer()
            self.footer
        }
        .onAppear { isValid = (vm.selectedModel != nil) }
    }

    var form: some View {
        StyledForm {
            Section {
                if vm.isLoading {
                    ProgressView("Loading models…")
                        .frame(maxWidth: .infinity, alignment: .center)
                } else if let errorMessage = vm.errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                    Button("Retry") { self.refetch() }
                } else if vm.models.isEmpty {
                    Text("No models found on your Ollama host.")
                    self.refreshButton
                } else {
                    Picker("Model", selection: $vm.selectedModel) {
                        ForEach(vm.models, id: \.self) { model in
                            Text(model).tag(Optional(model))
                        }
                    }
                    self.refreshButton
                }
            }

        }
        .task {
            self.refetch()
        }
        .onChange(of: vm.selectedModel) { oldValue, newValue in
            isValid = newValue != nil
            
            deps.roleSelection.apply(capability: .llm, instanceId: <#T##UUID#>, resourceID: vm.selectedModel)
        }
    }

    var refreshButton: some View {
        Button("Refresh list") {
            self.refetch()
        }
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
}
