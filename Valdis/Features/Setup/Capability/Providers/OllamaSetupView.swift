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
    private var store: StoreOf<OllamaSetupFeature>
    private let sessionState: SessionState?

    init(store: StoreOf<OllamaSetupFeature>, sessionState: SessionState?) {
        self.store = store
        self.sessionState = sessionState
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            baseURLField
            bearerField
            actionRow
        }
    }

    @ViewBuilder
    private var baseURLField: some View {
        HStack {
            TextField(
                "Ollama base URL",
                text: Binding(
                    get: { store.baseURL },
                    set: { store.send(.setBaseURL($0)) }
                )
            )
            .submitLabel(.go)
            #if !os(macOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .textContentType(.URL)
            #endif
            .onSubmit { store.send(.submit) }

            #if os(macOS)
                if store.baseURL != store.defaultBaseURL {
                    Button("Set default") {
                        store.send(.useDefaultURL)
                    }
                    .font(.caption)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                }
            #endif
        }
    }

    private var bearerField: some View {
        SecureField("Bearer (optional)", text: bearerBinding)
            .privacySensitive()
            #if !os(macOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            #endif
            .onSubmit { store.send(.submit) }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            statusMessage
                .contentTransition(.opacity)

            Spacer()

            Button("Poke") {
                store.send(.submit)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        if let sessionState {
            switch sessionState.phase {
            case .connecting, .disconnecting:
                checkingView("Let’s see if the beast is awake…")
            case .connected:
                Label(
                    "Llama is awake and ready 🦙✨",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
            case .failed:
                let message = sessionState.failure?.displayMessage.nonEmpty ?? "Llama is ignoring us."
                Label(
                    "No response from Ollama. Maybe it’s chewing grass… 🦙🌱 \(message)",
                    systemImage: "xmark.octagon.fill"
                )
                .foregroundStyle(.red)
            case .idle, .noop:
                EmptyView()
            }
        } else {
            EmptyView()
        }
    }

    private var bearerBinding: Binding<String> {
        Binding(
            get: {
                if store.bearer.isEmpty == false {
                    return store.bearer
                }
                if store.hasStoredSecret {
                    return bearerMask
                }
                return ""
            },
            set: { newValue in
                let token = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if token == bearerMask, (store.hasStoredSecret || store.bearer.isEmpty == false) {
                    return
                }
                store.send(.setBearer(token))
            }
        )
    }

    private let bearerMask = "********"

    @ViewBuilder
    private func checkingView(_ message: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text(message)
                .foregroundStyle(.secondary)
        }
    }
}
