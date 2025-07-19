//
//  SetupView.swift
//  Varis
//
//  Created by Alexander Vlasov on 6. 7. 2025..
//

import SwiftUI

let defaultURL = "http://localhost:11434"
let defaultAlias = "Local Ollama"

struct SetupView: View {
    @StateObject var modelManager = ModelManager()
    @State private var newURL: String = ""
    @State private var newAlias: String = ""
    @AppStorage("hasCompletedSetup") var hasCompletedSetup: Bool = false
    @State private var isConnecting: Bool = false

    private func addModel() async {
        isConnecting = true;
        await modelManager.addSource(
            url: newURL,
            alias: newAlias
        )
        isConnecting = false;
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !modelManager.sources.isEmpty {
                Picker("Model source", selection: $modelManager.selectedSource)
                {
                    ForEach(modelManager.sources) { source in
                        HStack {
                            Text(source.name)
                            Spacer()
                            Circle()
                                .fill(source.isAlive ? Color.green : Color.red)
                                .frame(width: 10, height: 10)
                        }.tag(source as ModelSource?)
                    }
                }
                .pickerStyle(.menu)

                if let selected = modelManager.selectedSource {
                    Picker("Model", selection: $modelManager.selectedModel) {
                        ForEach(selected.models, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Divider()
            }

            Text("Add new source")
                .font(.headline)
                .foregroundColor(.secondary)

            Grid(alignment: .leading, verticalSpacing: 10) {
                GridRow {
                    Text("URL:")
                        .foregroundColor(.secondary)
                    TextField(
                        modelManager.sources.isEmpty
                            ? defaultURL : "https://",
                        text: $newURL
                    )
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .onSubmit {
                        Task {
                            await addModel()
                        }
                    }
                }
                if let error = modelManager.errorMessage {
                    GridRow {
                        Text("")
                        Text(error)
                            .foregroundColor(.red)
                    }
                }
                GridRow {
                    Text("Alias:")
                        .foregroundColor(.secondary)
                    TextField(
                        modelManager.sources.isEmpty ? defaultAlias : "",
                        text: $newAlias
                    )
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .onSubmit {
                        Task {
                            await addModel()
                        }
                    }

                }
                GridRow {
                    Text(" ")
                    if isConnecting {
                        HStack {
                            ProgressView()
                                .scaleEffect(0.7)
                            Text("Connecting...")
                        }
                    } else {
                        Button("Add") {
                            Task {
                                await addModel()
                            }
                        }
                    }
                }
            }

            Spacer()

            HStack {
                Button("Apply") {
                    hasCompletedSetup = true
                    // Закрытие вью можно реализовать через @Environment(\.dismiss) если нужно
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 36)
                .disabled(modelManager.selectedModel == nil && !isConnecting)
            }
            .frame(maxWidth: .infinity)

        }
        .padding()
        .navigationTitle("Setup")
    }
}

#Preview {
    SetupView()
}
