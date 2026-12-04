//
//  ServerBackedSetupView.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct ServerBackedSetupView: View {
    private var store: StoreOf<ServerBackedSetupFeature>
    private let sessionState: SessionState?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case host
        case port
        case password
    }

    init(store: StoreOf<ServerBackedSetupFeature>, sessionState: SessionState?) {
        self.store = store
        self.sessionState = sessionState
    }

    var body: some View {
        connectionSection
            .onAppear {
                store.send(.sessionStateUpdated(sessionState))
            }
            .onChange(of: sessionState) { _, updated in
                store.send(.sessionStateUpdated(updated))
            }
            #if os(iOS)
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        if focusedField == .port {
                            Spacer()
                            Button("Next") {
                                focusedField = .password
                            }
                        }
                    }
                }
            #endif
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
                .focused($focusedField, equals: .host)
                .submitLabel(.next)
                .disableAutocorrection(true)
                #if os(iOS)
                    .autocapitalization(.none)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                #endif
                .onSubmit {
                    focusedField = store.showsPortField ? .port : .password
                }

            if store.host.isEmpty == false {
                Button {
                    store.send(.setHost(""))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear host")
            }
        }
    }

    @ViewBuilder
    private var connectionSection: some View {
        Section {
            hostField
            if store.showsPortField {
                portField
            }
            passwordField
            actionRow
        } header: {
            Text("Configuration")
        } footer: {
            tailscaleHelpContent
        }
    }

    private var tailscaleHelpContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(iOS)
                Text("Need help connecting to your Mac using Tailscale? See the Tailscale setup guide.")
                    .foregroundStyle(.secondary)
            #else
                Text("Need help connecting to another Mac using Tailscale? See the Tailscale setup guide.")
                    .foregroundStyle(.secondary)
            #endif

            Link("Tailscale setup guide", destination: AppEnvironment.shared.tailscaleHelpLink)
                .font(.footnote)
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            .focused($focusedField, equals: .port)
            .submitLabel(.next)
            #if os(iOS)
                .keyboardType(.numberPad)
            #endif
            .onSubmit { focusedField = .password }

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

    private var passwordField: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField(
                    "Server password (optional)",
                    text: passwordBinding
                )
                .focused($focusedField, equals: .password)
                .submitLabel(.go)
                .onSubmit { store.send(.submit) }
                .privacySensitive()
                #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                #endif

                if showClearButton {
                    Button {
                        store.send(.setPassword(""))
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear password")
                }

                HelpButton(accessibilityLabel: "Server password help") {
                    passwordHelpContent
                }
            }
        }
        .padding(.top, 4)
    }

    private var passwordHelpContent: some View {
        Group {
            Text("If you set a password on your Mac server, copy that same password here.")
            Text("Leave empty when your server has no password.")
        }
    }

    private var passwordBinding: Binding<String> {
        Binding(
            get: { store.password },
            set: { store.send(.setPassword($0)) }
        )
    }

    private var showClearButton: Bool {
        store.password.isEmpty == false || store.hasStoredSecret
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
                statusMessageDuringConnection
            case .connected:
                Label("Mac is awake and ready ✨", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                statusMessageForFailure(
                    message: failureText(message: sessionState.failure?.displayMessage ?? "Connection failed")
                )
            case .idle, .noop:
                EmptyView()
            }
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusMessageDuringConnection: some View {
        if store.lastConnectionFailure == nil && store.lastFailure == nil {
            checkingView("Checking if server is awake…")
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                connectionFailureStack()
            }
        }
    }

    @ViewBuilder
    private func statusMessageForFailure(message: String) -> some View {
        let messages = uniqueMessages([
            store.lastConnectionFailure?.displayMessage,
            message,
        ])
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(messages, id: \.self) { item in
                    Text(item)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func connectionFailureStack() -> some View {
        let messages = uniqueMessages([
            store.lastConnectionFailure?.displayMessage,
            store.lastFailure?.displayMessage,
        ])
        VStack(alignment: .leading, spacing: 2) {
            ForEach(messages, id: \.self) { item in
                Text(item)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    private func failureText(message: String) -> String {
        let simplified = simplifiedFailureMessage(from: message)
        if simplified.isEmpty {
            return "No response from server."
        }
        return simplified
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

    private func uniqueMessages(_ messages: [String?]) -> [String] {
        var unique: [String] = []
        for message in messages {
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard trimmed.isEmpty == false else { continue }
            if unique.contains(trimmed) == false {
                unique.append(trimmed)
            }
        }
        return unique
    }
}
