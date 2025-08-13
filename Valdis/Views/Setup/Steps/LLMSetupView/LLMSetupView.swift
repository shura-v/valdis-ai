//
//  LLMSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//


import SwiftUI

struct LLMSetupView: View {
    let onBack: () -> Void
    let onContinue: () -> Void

    @State private var models: [String] = []
    @State private var selectedModel: String?
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    private func loadModels() {
        // TODO: Replace with a real fetch from your Ollama endpoint
        // e.g., GET http://<host>:<port>/api/tags and map to names
        isLoading = true
        errorMessage = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            // Mock data for now
            self.models = [
                "llama3",
                "qwen2.5:7b",
                "mistral:7b",
                "phi3:mini"
            ]
            if self.selectedModel == nil { self.selectedModel = self.models.first }
            self.isLoading = false
        }
    }

    var body: some View {
        SetupStepView(
            onBack: onBack,
            onContinue: onContinue
        ) {
            Form {
                Section("Text model") {
                    if isLoading {
                        ProgressView("Loading models…")
                    } else if let errorMessage = errorMessage {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorMessage)
                                .foregroundStyle(.red)
                            Button("Retry") { loadModels() }
                        }
                    } else if models.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No models found on your Ollama host.")
                            Text("Tip: install a model, then refresh.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("Refresh list") { loadModels() }
                        }
                    } else {
                        Picker("Model", selection: $selectedModel) {
                            ForEach(models, id: \.self) { model in
                                Text(model).tag(Optional(model))
                            }
                        }
//                        .pickerStyle(.navigationLink)

                        Button("Refresh list") { loadModels() }
                    }
                }

                Section("Need a model?") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Install models with Ollama:")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("ollama pull llama3")
                            .font(.callout)
                            .monospaced()
                        Text("Then come back and refresh the list.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                   }
                }
            }
            .onAppear {
                if models.isEmpty { loadModels() }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #else
            .formStyle(.grouped)
            #endif
        }
    }
}

#Preview { LLMSetupView(onBack: {}, onContinue: {}) }
