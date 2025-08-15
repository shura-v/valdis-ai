//
//  OllamaSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Observation
import SwiftUI

struct OllamaSetupView: View {
    @EnvironmentObject private var deps: AppDependencies

    @State private var vm = LLMProviderSetupViewModel(.ollama)
    @Binding var isValid: Bool

    private var bearer: Binding<String> {
        Binding(
            get: {
                // показываем не реальное значение, а плейсхолдер, если токен уже есть
                if let s = vm.secrets[.bearer], s.stringValue?.isEmpty == false {
                    return "********"
                }
                return ""
            },
            set: { newValue in
                // если юзер не менял значение (оставил плейсхолдер), ничего не пишем
                if newValue == "********" { return }
                // запись нового значения
                vm.secrets.set(Secret(kind: .bearer, value: Data(newValue.utf8)))
            }
        )
    }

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
            do {
                try deps.llmRepo.update(
                    kind: .ollama,
                    modelName: nil,
                    baseURL: vm.baseURL,
                    secrets: vm.secrets
                )
            } catch {
                print("Failed to update LLM repo: \(error)")
            }
        }
    }

    var body: some View {
        SetupContainerView(alignment: .center) {
            Text(
                NSLocalizedString("Poke your llama", comment: "setup title")
            )
            .font(.largeTitle).bold().padding(.top, 24)

            self.form
            Spacer()

            if vm.status == .fail {
                self.footer
            }
        }
        .onDisappear { vm.cancelPendingChecks() }
        .task {
            await vm.prefillFromRepo(deps)
            await checkConnection()
        }
    }

    var form: some View {
        StyledForm {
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
                    if vm.baseURL != OllamaProvider.defaultURL {
                        Button(
                            NSLocalizedString(
                                "Set default",
                                comment: "reset base url"
                            )
                        ) { vm.baseURL = OllamaProvider.defaultURL }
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
                    text: bearer
                )
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                #endif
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
    }

    var footer: some View {
        SetupFooterView {
            Text(
                NSLocalizedString(
                    "Valdis needs a computer running Ollama.",
                    comment: "footer heading"
                )
            )

            #if os(macOS)
                Text(
                    NSLocalizedString(
                        "On this Mac: install and run Ollama, then press “Poke”.",
                        comment: "footer mac local"
                    )
                )
            #endif

            Text(
                NSLocalizedString(
                    "On another Mac/PC: keep Ollama running and enter its address here.",
                    comment: "footer remote"
                )
            )

            Text(
                NSLocalizedString(
                    "Add a Bearer token if your server requires it.",
                    comment: "footer remote"
                )
            )

            #if os(macOS)
                Link(
                    NSLocalizedString(
                        "Download Ollama",
                        comment: "download link title"
                    ),
                    destination: URL(string: "https://ollama.com/download/mac")!
                ).padding(.top, 4)
            #endif
        }
        #if os(iOS)
        .font(.footnote)
        #endif
    }
}
