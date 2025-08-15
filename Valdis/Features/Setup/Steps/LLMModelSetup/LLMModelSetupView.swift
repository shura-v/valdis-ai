//
//  LLMModelSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct LLMModelSetupView: SetupStepView {
    @Binding var isValid: Bool
    
    @EnvironmentObject private var deps: AppDependencies
    @State private var vm = LLMSetupViewModel()
    
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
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
                    Button("Retry") { Task { await vm.fetchModels(deps: deps) } }
                } else if vm.models.isEmpty {
                    Text("No models found on your Ollama host.")
                    Button("Refresh list") { Task { await vm.fetchModels(deps: deps) } }
                } else {
                    Picker("Model", selection: $vm.selectedModel) {
                        ForEach(vm.models, id: \.self) { model in
                            Text(model).tag(Optional(model))
                        }
                    }
                    
                    Button("Refresh list") { Task { await vm.fetchModels(deps: deps) } }
                }
            }
           
        }
        .task {
            await vm.fetchModels(deps: deps)
        }
        .onChange(of: vm.selectedModel) { isValid = (vm.selectedModel != nil) }
    }
    
    var footer: some View {
        SetupFooterView {
            Text("Install models with Ollama:")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("ollama pull llama3")
                .font(.callout)
                .monospaced()
            Text("Then come back and refresh the list.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            
            Link(
                NSLocalizedString("Models library", comment: "models library"),
                destination: URL(string: "https://ollama.com/library")!
            ).padding(.top, 4)
        }
    }
}
