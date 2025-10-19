//
//  ServerBackedSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025.
//

import ComposableArchitecture
import SwiftUI

struct ServerBackedSetupView: View {
    let store: StoreOf<ServerBackedSetupFeature>

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            VStack(alignment: .leading, spacing: 16) {
                hostField(viewStore: viewStore)
                if viewStore.showsPortField {
                    portField(viewStore: viewStore)
                }
                actionRow(viewStore: viewStore)
            }
        }
    }

    private func hostField(
        viewStore: ViewStore<ServerBackedSetupFeature.State, ServerBackedSetupFeature.Action>
    ) -> some View {
        HStack(spacing: 8) {
            TextField(
                "Server host",
                text: viewStore.binding(get: \.host, send: ServerBackedSetupFeature.Action.setHost)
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
    }

    private func portField(
        viewStore: ViewStore<ServerBackedSetupFeature.State, ServerBackedSetupFeature.Action>
    ) -> some View {
        HStack(spacing: 8) {
            TextField(
                "Port",
                text: viewStore.binding(get: \.port, send: ServerBackedSetupFeature.Action.setPort)
            )
            .frame(maxWidth: .infinity)
            .submitLabel(.done)
            #if os(iOS)
                .keyboardType(.numberPad)
            #endif
            .onSubmit { viewStore.send(.submit) }

            if viewStore.portValue != ServerBackedSetupFeature.defaultPort {
                Button("Set default") {
                    viewStore.send(.setPortToDefault)
                }
                .font(.caption)
                .controlSize(.small)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func actionRow(
        viewStore: ViewStore<ServerBackedSetupFeature.State, ServerBackedSetupFeature.Action>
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
            .disabled(viewStore.canSubmit == false)
        }
    }

    @ViewBuilder
    private func statusMessage(
        viewStore: ViewStore<ServerBackedSetupFeature.State, ServerBackedSetupFeature.Action>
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

}
