//
//  OllamaSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct OllamaSetupView: View {
    let store: StoreOf<LLMProviderSelectionFeature>

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            SetupContainerView(title: "Poke your llama") {
                form(viewStore: viewStore)
                footer
            }
        }
    }

    @ViewBuilder
    private func form(viewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>) -> some View {
        Form {
            Section {
                HStack {
                    TextField(
                        "Ollama base URL",
                        text: viewStore.binding(
                            get: \.baseURL,
                            send: LLMProviderSelectionFeature.Action.setBaseURL
                        )
                    )
                    .submitLabel(.go)
                    #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                    #endif
                    .onSubmit { viewStore.send(.submit) }

                    #if os(macOS)
                        if viewStore.baseURL != viewStore.defaultBaseURL {
                            Button("Set default") {
                                viewStore.send(.useDefaultURL)
                            }
                            .font(.caption)
                            .controlSize(.small)
                            .foregroundStyle(.secondary)
                        }
                    #endif
                }

                SecureField("Bearer (optional)", text: bearerBinding(viewStore: viewStore))
                    .privacySensitive()
                    #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    #endif
                    .onSubmit { viewStore.send(.submit) }

                HStack(spacing: 8) {
                    statusMessage(viewStore: viewStore)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: viewStore.status)

                    Spacer()

                    Button("Poke") {
                        viewStore.send(.submit)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        viewStore.isChecking ||
                            viewStore.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        .styledForm()
    }

    @ViewBuilder
    private func statusMessage(
        viewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>
    ) -> some View {
        if viewStore.isChecking {
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Let’s see if the beast is awake…")
                    .foregroundStyle(.secondary)
            }
        } else {
            switch viewStore.status {
            case .idle:
                EmptyView()
            case .success:
                Label(
                    "Llama is awake and ready 🦙✨",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
            case let .failure(message):
                Label(
                    "No response from Ollama. Maybe it’s chewing grass… 🦙🌱 \(message.nonEmpty ?? "")",
                    systemImage: "xmark.octagon.fill"
                )
                .foregroundStyle(.red)
            }
        }
    }

    private func bearerBinding(
        viewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>
    ) -> Binding<String> {
        Binding(
            get: {
                if viewStore.bearer.isEmpty == false {
                    return viewStore.bearer
                }
                if viewStore.hasStoredSecret {
                    return bearerMask
                }
                return ""
            },
            set: { newValue in
                let token = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if token == bearerMask, (viewStore.hasStoredSecret || viewStore.bearer.isEmpty == false) {
                    return
                }
                viewStore.send(.setBearer(token))
            }
        )
    }

    private var footer: some View {
        let appName = AppEnvironment.shared.appName

        return SetupFooterView {
            SetupFooterText("\(appName) needs an OpenAI-compatible API server.")
            SetupFooterText("Today, \(appName) supports Ollama.")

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

    private let bearerMask = "********"
}
