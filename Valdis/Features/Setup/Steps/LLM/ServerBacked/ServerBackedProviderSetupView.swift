//
//  ServerBackedProviderSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025.
//

import ComposableArchitecture
import SwiftUI

struct ServerBackedProviderSetupView: View {
    let store: StoreOf<ServerBackedProviderSetupFeature>
    @Binding private var isValid: Bool

    init(store: StoreOf<ServerBackedProviderSetupFeature>, isValid: Binding<Bool>) {
        self.store = store
        self._isValid = isValid
    }

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            SetupContainerView(title: "Connect to your Mac") {
                form(viewStore: viewStore)
                footer
            }
            .onAppear { isValid = viewStore.isValid }
            .onChange(of: viewStore.isValid) { _, newValue in
                isValid = newValue
            }
        }
    }

    @ViewBuilder
    private func form(viewStore: ViewStore<ServerBackedProviderSetupFeature.State, ServerBackedProviderSetupFeature.Action>) -> some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    TextField(
                        "Server host",
                        text: viewStore.binding(get: \.host, send: ServerBackedProviderSetupFeature.Action.setHost)
                    )
                    .frame(maxWidth: .infinity)
                    .submitLabel(.next)
                    .disableAutocorrection(true)
                    #if os(iOS)
                        .autocapitalization(.none)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit { viewStore.send(.submit) }

                    if viewStore.host.isEmpty == false {
                        Button {
                            viewStore.send(.setHost(""))
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear host")
                    }
                }

                if viewStore.showsPortField {
                    HStack(spacing: 8) {
                        TextField(
                            "Port",
                            text: viewStore.binding(get: \.port, send: ServerBackedProviderSetupFeature.Action.setPort)
                        )
                        .frame(maxWidth: .infinity)
                        .submitLabel(.done)
                        #if os(iOS)
                            .keyboardType(.numberPad)
                        #endif
                        .onSubmit { viewStore.send(.submit) }

                        if viewStore.portValue != ServerBackedProviderSetupFeature.defaultPort {
                            Button("Set default") {
                                viewStore.send(.setPortToDefault)
                            }
                            .font(.caption)
                            .controlSize(.small)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 8) {
                    statusMessage(viewStore: viewStore)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: viewStore.status)

                    Spacer()

                    Button("Poke") {
                        viewStore.send(.submit)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewStore.canSubmit == false)
                }
            }
        }
        .styledForm()
    }

    @ViewBuilder
    private func statusMessage(
        viewStore: ViewStore<ServerBackedProviderSetupFeature.State, ServerBackedProviderSetupFeature.Action>
    ) -> some View {
        switch viewStore.status {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Checking if server is awake…")
                    .foregroundStyle(.secondary)
            }
        case .success:
            Label("Server is awake ✨", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .failure(message):
            Label(failureText(message: message), systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }

    private func failureText(message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "No response from server."
        }
        return "No response from server. \(trimmed)"
    }

    private var footer: some View {
        SetupFooterView {
            SetupFooterText("Keep \(AppEnvironment.shared.appName) running on a Mac and expose its server.\n" +
                "Enter its IP or hostname and port, then tap “Poke”.")
        }
    }
}
