//
//  ProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Observation
import SwiftUI

struct ProviderStep: View {
    @EnvironmentObject private var deps: AppDependencies

    @State private var vm = ProviderStepViewModel()

    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    private func checkConnection() async {
        if vm.isChecking { return }
        await MainActor.run { self.isValid = false }
        await vm.checkConnection()

        await MainActor.run {
            self.isValid = vm.canProceed
            if vm.canProceed { self.onCanProceed() }
        }
    }

    private func onCanProceed() {
        Task {
            let trimmedBearer = vm.bearerToken.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            let secret = Secret(
                kind: .bearer,
                value: trimmedBearer.isEmpty
                    ? nil : trimmedBearer.data(using: .utf8)
            )
            do {
                try deps.llmRepo.update(
                    kind: .ollama,
                    modelName: nil,
                    baseURL: vm.baseURL,
                    secret: secret
                )
            } catch {
                print("Failed to update LLM repo: \(error)")
            }
        }
    }

    var body: some View {
        StepContainer(alignment: .center) {
            Text(
                NSLocalizedString("Poke your llama", comment: "setup title")
            )
            .font(.largeTitle).bold().padding(.top, 24)

            self.form
            Spacer()
            self.footer
        }
        .onDisappear { vm.cancelPendingChecks() }
        .task {
            await vm.prefillFromRepo(deps)
            await checkConnection()
        }
    }

    var form: some View {
        Form {
            Section {
                HStack {
                    TextField(
                        NSLocalizedString(
                            "Ollama base URL",
                            comment: "ollama url placeholder"
                        ),
                        text: $vm.baseURL
                    )
                    .submitLabel(.go)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    #endif
                    .onSubmit {
                        Task { await checkConnection() }
                    }
                    if vm.baseURL != DefaultOllamaClient.defaultURL {
                        Button(
                            NSLocalizedString(
                                "Set default",
                                comment: "reset base url"
                            )
                        ) { vm.baseURL = DefaultOllamaClient.defaultURL }
                        .font(.caption)
                        .controlSize(.small)
                        .foregroundStyle(.secondary)
                    }
                }

                SecureField(
                    NSLocalizedString(
                        "Bearer (optional)",
                        comment: "bearer label"
                    ),
                    text: $vm.bearerToken
                )
                .onSubmit {
                    Task { await checkConnection() }
                }

                HStack(spacing: 8) {
                    Group {
                        if vm.isChecking {
                            ProgressView()
                            Text(
                                NSLocalizedString(
                                    "Let’s see if the beast is awake…",
                                    comment: "checking status"
                                )
                            )
                            .foregroundStyle(.secondary)
                        } else {
                            switch vm.status {
                            case .ok:
                                Label(
                                    NSLocalizedString(
                                        "Llama is awake and ready 🦙✨",
                                        comment: "status ok"
                                    ),
                                    systemImage: "checkmark.circle.fill"
                                )
                                .foregroundStyle(.green)
                            case .fail:
                                Label(
                                    NSLocalizedString(
                                        "No response from Ollama. Maybe it’s chewing grass… 🦙🌱",
                                        comment: "status fail"
                                    ),
                                    systemImage: "xmark.octagon.fill"
                                )
                                .foregroundStyle(.red)
                            case .none:
                                EmptyView()
                            }
                        }
                    }
                    .animation(.default, value: vm.isChecking)
                    .animation(.default, value: vm.status)

                    Spacer()

                    Button(NSLocalizedString("Poke", comment: "manual ping")) {
                        Task { await checkConnection() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isChecking)
                }

            }

        }
        #if os(iOS)
            .listStyle(.insetGrouped)
        #else
            .formStyle(.grouped)
        #endif
    }

    var footer: some View {
        OnboardingFooter {
            //            if vm.status == .fail {
            Text(
                NSLocalizedString(
                    "Ollama is required for Valdis to work. Try running it, or download if you haven’t yet.",
                    comment: "footer explanation"
                )
            )

            Link(
                NSLocalizedString(
                    "Download Ollama",
                    comment: "download link title"
                ),
                destination: URL(string: "https://ollama.com/download/mac")!
            )
            //            }
        }
    }
}

#Preview {
    ProviderStep(isValid: .constant(true))
        .environmentObject(AppDependencies.preview)
}
