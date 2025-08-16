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

    @State private var vm = OllamaSetupViewModel()
    @Binding var isValid: Bool

    private var bearer: Binding<String> {
        Binding(
            get: {
                // показываем не реальное значение, а плейсхолдер, если токен уже есть
                if !vm.bearer.isEmpty {
                    return "********"
                }
                return ""
            },
            set: { newValue in
                // если юзер не менял значение (оставил плейсхолдер), ничего не пишем
                if newValue == "********" { return }
                // запись нового значения
                vm.bearer = newValue
            }
        )
    }

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    private func checkConnection() async {
        if vm.isChecking { return }
        await MainActor.run { self.isValid = false }
        
        await vm.checkConnection(deps: deps)

        await MainActor.run {
            self.isValid = vm.canProceed
            if vm.canProceed { self.onCanProceed() }
        }
    }

    private func onCanProceed() {
        Task {
            _ = deps.providerInstances.create(
                capability: .llm,
                providerKind: .ollama,
                baseURL: vm.baseURL,
                secret: vm.bearer,
            )
        }
    }

    var body: some View {
        SetupContainerView {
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
            SetupFooterText("Valdis needs a computer running Ollama.")

            #if os(macOS)
                SetupFooterText("On this Mac: install and run Ollama, then press “Poke”.")
            #endif

            SetupFooterText("On another Mac/PC: keep Ollama running and enter its address here.")

            SetupFooterText("Add a Bearer token if your server requires it.")

            #if os(macOS)
                SetupFooterLink(
                    title: "Download Ollama",
                    url: URL(string: "https://ollama.com/download/mac")!
                )
            #endif
        }
    }
}
