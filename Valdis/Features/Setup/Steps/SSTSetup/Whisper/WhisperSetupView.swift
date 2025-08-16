//
//  WhisperSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import SwiftUI

extension String {
    fileprivate var whisperDisplayName: String {
        self
            .replacingOccurrences(of: "openai_whisper", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .capitalized
    }
}

struct WhisperSetupView: View {
    @EnvironmentObject private var deps: AppDependencies

    @Binding var isValid: Bool
    @StateObject var vm = ModelDownloadVM()

    @State var selectedModel: String? = nil
    @State var modelSupport: STTModelSupport = STTModelSupport(defaultModel: "", supportedModels: [])

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }
    var body: some View {
        SetupContainerView {
            Text("Speech recognition")
                .font(.largeTitle).bold().padding(.top, 24)
            self.form
            Spacer()
            self.footer
        }
        .task {
            await updateModelSupport()
        }
    }
    
    func updateModelSupport() async {
        let whisper = deps.makeSTTFacade(kind: .whisper)
        modelSupport = await whisper.loadModelSupport()
        if selectedModel == nil {
            selectedModel = modelSupport.defaultModel
        }
    }

    var form: some View {
        StyledForm {
            Group {
                if modelSupport.supportedModels.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading available models…")
                            .foregroundStyle(.secondary)
                        Button("Reload") {
                            Task {
                                await updateModelSupport()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .multilineTextAlignment(.center)
                } else {
                    Section {
                        Picker(
                            "Model",
                            selection: Binding(
                                get: { selectedModel ?? "" },
                                set: { newValue in
                                    selectedModel =
                                        newValue.isEmpty ? nil : newValue
                                }
                            )
                        ) {
                            ForEach(modelSupport.supportedModels, id: \.self) {
                                model in
                                let displayName =
                                    model.whisperDisplayName
                                    + (model == modelSupport.defaultModel
                                        ? " (Recommended)" : "")
                                Text(displayName).tag(model)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(vm.fraction != nil || vm.isDownloading)

                        self.downloader
                    }
                }
            }
        }.task {
            isValid = false
        }
    }
    
    var downloader: some View {
        VStack {
            if vm.isDownloading {
                ProgressView(value: vm.fraction ?? 0) {
                    Text(vm.statusText).monospaced()
                }
                if vm.errorMessage == nil {
                    Text("Downloads continue only while the app is open")
                }
            } else {
                Button("Download") {
                    if let v = selectedModel, !v.isEmpty {
                        Task {
                            self.isValid = false
                            self.isValid = await vm.start(deps: deps, variant: v)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedModel?.isEmpty != false)
            }

            if let err = vm.errorMessage {
                Text(err).foregroundStyle(.red)
            }
        }.frame(maxWidth: .infinity, alignment: .center)

    }

    var footer: some View {
        SetupFooterView {
            SetupFooterText(
                "Explore the official guide with models, their memory needs, speed trade-offs, and language support — so you can pick the perfect fit."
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
}
