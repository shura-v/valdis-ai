//
//  ServerBackedSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025.
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct ServerBackedSetupView: View {
    private var store: StoreOf<ServerBackedSetupFeature>
    private let sessionState: SessionState?

    init(store: StoreOf<ServerBackedSetupFeature>, sessionState: SessionState?) {
        self.store = store
        self.sessionState = sessionState
    }

    var body: some View {
        Group {
            connectionSection
            payloadLimitSection
        }
    }

    private var endpointBinding: Binding<String> {
        Binding(
            get: { store.host },
            set: { store.send(.setHost($0)) }
        )
    }

    private var hostField: some View {
        HStack(spacing: 8) {
            TextField("Mac endpoint", text: endpointBinding)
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

    @ViewBuilder
    private var connectionSection: some View {
        Section(header: Text("Configuration")) {
            hostField
            if store.showsPortField {
                portField
            }
            actionRow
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

    @ViewBuilder
    private var payloadLimitSection: some View {
        Section(header: Text("Payload limit")) {
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { Double(store.payloadLimitSlider) },
                        set: { store.send(.setPayloadLimitSlider(Int($0.rounded()))) }
                    ),
                    in: Double(ServerBackedSetupFeature.minPayloadLimitKiB)...Double(ServerBackedSetupFeature.maxPayloadLimitKiB),
                    step: 10,
                    onEditingChanged: { isEditing in
                        if isEditing == false {
                            store.send(.commitPayloadLimitSlider)
                        }
                    }
                )
                Text("\(store.payloadLimitSlider) KiB")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if store.payloadLimit != ServerBackedSetupFeature.maxPayloadLimitKiB {
                    Button("Set default") {
                        store.send(.setPayloadLimitToDefault)
                    }
                    .font(.caption)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                }
            }
        }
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
                checkingView("Checking if server is awake…")
            case .connected:
                Label("Server is awake ✨", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                Label(
                    failureText(message: sessionState.failure?.displayMessage ?? "Connection failed"),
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

    private func failureText(message: String) -> String {
        let simplified = simplifiedFailureMessage(from: message)
        if simplified.isEmpty {
            return "No response from server."
        }
        return "No response from server. \(simplified)"
    }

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

    private func simplifiedFailureMessage(from message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return "" }

        if trimmed.range(of: "invalid base url", options: .caseInsensitive) != nil {
            return "Invalid base URL."
        }

        return trimmed
    }
}
