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
    @Perception.Bindable private var store: StoreOf<OllamaSetupFeature>

    init(store: StoreOf<OllamaSetupFeature>) {
        self._store = Perception.Bindable(store)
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
                .animation(.easeInOut(duration: 0.2), value: store.status)

            Spacer()

            Button("Poke") {
                store.send(.submit)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                store.isChecking ||
                    store.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        if store.isChecking {
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Let’s see if the beast is awake…")
                    .foregroundStyle(.secondary)
            }
        } else {
            switch store.status {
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
}
