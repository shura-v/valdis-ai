//
//  ServerBackedSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025.
//

import ComposableArchitecture
import SwiftUI

struct ServerBackedSetupView: View {
    @Perception.Bindable private var store: StoreOf<ServerBackedSetupFeature>

    init(store: StoreOf<ServerBackedSetupFeature>) {
        self._store = Perception.Bindable(store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hostField
            if store.showsPortField {
                portField
            }
            actionRow
        }
    }

    private var hostField: some View {
        HStack(spacing: 8) {
            TextField(
                "Server host",
                text: Binding(
                    get: { store.host },
                    set: { store.send(.setHost($0)) }
                )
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
            .onSubmit { store.send(.submit) }

            if store.host.isEmpty == false {
                Button {
                    store.send(.setHost(""))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear host")
            }
        }
    }

    private var portField: some View {
        HStack(spacing: 8) {
            TextField(
                "Port",
                text: Binding(
                    get: { store.port },
                    set: { store.send(.setPort($0)) }
                )
            )
            .frame(maxWidth: .infinity)
            .submitLabel(.done)
            #if os(iOS)
                .keyboardType(.numberPad)
            #endif
            .onSubmit { store.send(.submit) }

            if store.portValue != ServerBackedSetupFeature.defaultPort {
                Button("Set default") {
                    store.send(.setPortToDefault)
                }
                .font(.caption)
                .controlSize(.small)
                .foregroundStyle(.secondary)
            }
        }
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
            .disabled(store.canSubmit == false)
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        switch store.status {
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

}
