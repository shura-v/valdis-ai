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
    let store: StoreOf<OllamaSetupFeature>

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            VStack(alignment: .leading, spacing: 16) {
                baseURLField(viewStore: viewStore)
                bearerField(viewStore: viewStore)
                actionRow(viewStore: viewStore)
            }
        }
    }

    @ViewBuilder
    private func baseURLField(
        viewStore: ViewStore<OllamaSetupFeature.State, OllamaSetupFeature.Action>
    ) -> some View {
        HStack {
            TextField(
                "Ollama base URL",
                text: viewStore.binding(
                    get: \.baseURL,
                    send: OllamaSetupFeature.Action.setBaseURL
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
    }

    private func bearerField(
        viewStore: ViewStore<OllamaSetupFeature.State, OllamaSetupFeature.Action>
    ) -> some View {
        SecureField("Bearer (optional)", text: bearerBinding(viewStore: viewStore))
            .privacySensitive()
            #if !os(macOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            #endif
            .onSubmit { viewStore.send(.submit) }
    }

    private func actionRow(
        viewStore: ViewStore<OllamaSetupFeature.State, OllamaSetupFeature.Action>
    ) -> some View {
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

    @ViewBuilder
    private func statusMessage(
        viewStore: ViewStore<OllamaSetupFeature.State, OllamaSetupFeature.Action>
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
        viewStore: ViewStore<OllamaSetupFeature.State, OllamaSetupFeature.Action>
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

    private let bearerMask = "********"
}
