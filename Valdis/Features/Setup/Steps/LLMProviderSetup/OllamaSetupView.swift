//
//  OllamaSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import Observation
import SwiftUI

struct OllamaSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext
    @State var vm = OllamaSetupViewModel()
    @Binding var isValid: Bool

    @State var selectedInstanceId: UUID?

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            Text("Poke your llama")
                .font(.largeTitle)
                .bold()
                .padding(.top, 24)

            self.form

            Spacer()

            if vm.status == .fail {
                self.footer
            }
        }
        .onDisappear { vm.cancelPendingChecks() }
        .task(id: selection.llm?.instanceId) {
            selectedInstanceId = selection.llm?.instanceId
            if let id = selectedInstanceId,
                let inst = deps.providerInstances.get(id: id)
            {
                vm.attachInstance(instance: inst)
                await checkConnection()
            }
        }
    }

    var form: some View {
        StyledForm {
            Section {
                HStack {
                    TextField("Ollama base URL", text: $vm.baseURL)
                        .submitLabel(.go)
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                        #endif
                        .onSubmit {
                            Task { await onPoke() }
                        }
                    #if os(macOS)
                    if vm.baseURL != vm.defaultURL {
                        Button("Set default") {
                            vm.baseURL = vm.defaultURL
                        }

                        .font(.caption)
                        .controlSize(.small)
                        .foregroundStyle(.secondary)
                    }
                    #endif
                }

                SecureField("Bearer (optional)", text: bearer)
                    .privacySensitive()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    #endif
                    .onSubmit {
                        Task { await onPoke() }
                    }

                HStack(spacing: 8) {
                    Group {
                        if vm.isChecking {
                            ProgressView()
                                #if os(macOS)
                                    .controlSize(.small)
                                #else
                                    .scaleEffect(0.9)
                                #endif
                            Text("Let’s see if the beast is awake…")
                                .foregroundStyle(.secondary)
                        } else {
                            switch vm.status {
                            case .ok:
                                Label(
                                    "Llama is awake and ready 🦙✨",
                                    systemImage: "checkmark.circle.fill"
                                )
                                .foregroundStyle(.green)
                            case .fail:
                                Label(
                                    "No response from Ollama. Maybe it’s chewing grass… 🦙🌱 Error message: \(vm.errorMessage ?? "No message 🤷‍♂️")",
                                    systemImage: "xmark.octagon.fill"
                                )
                                .foregroundStyle(.red)
                            case .none:
                                EmptyView()
                            }
                        }
                    }
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: vm.status)

                    Spacer()

                    Button("Poke") {
                        Task { await onPoke() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isChecking || vm.baseURL.isEmpty)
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

    // MARK: - Helpers
    private let bearerMask = "********"

    private var bearer: Binding<String> {
        Binding(
            get: {
                // show a placeholder instead of the real token if it is already stored
                if !vm.bearer.isEmpty || !vm.keychainRef.isEmpty {
                    return bearerMask
                }
                return ""
            },
            set: { newValue in
                // If the user kept the placeholder and we already have a stored secret, do nothing
                let token = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if token == bearerMask, !vm.bearer.isEmpty || !vm.keychainRef.isEmpty {
                    return
                }
                // Write the new value:
                //  - non-empty token → use raw bearer and drop keychainRef
                //  - empty token     → clear both (remove secret)
                vm.bearer = token
                vm.keychainRef = ""
            }
        )
    }

    // MARK: - Actions
    @MainActor
    private func checkConnection() async {
        if vm.isChecking { return }
        isValid = false
        await vm.checkConnection(deps: deps)
        isValid = vm.status == .ok
    }

    /// Poke = consciously select current instance and then verify connectivity
    @MainActor
    private func onPoke() async {
        persistOllamaInstance()
        await checkConnection()
    }

    /// We do not mutate `selectedInstanceId` here. Poke persists to SwiftData (RoleSelection/LastInstance),
    /// and SelectionContextProvider projects that change back to the parent which updates the binding.
    @MainActor
    private func persistOllamaInstance() {
        guard let existing = selectedInstanceId else {
            assertionFailure(
                "persistOllamaInstance(): selectedInstanceId is nil. This screen expects SelectionContext.llm?.instanceId to be set before persisting."
            )
            return
        }
        _ = deps.providerInstances.edit(
            id: existing,
            baseURL: vm.baseURL,
            secret: vm.keychainRef.isEmpty ? vm.bearer : nil
        )
        deps.applySelection(capability: .llm, providerKind: .ollama, instanceId: existing)
    }
}
