//
//  ServerSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct ServerSetupView: View {
    @ObservedObject private var store: StoreOf<ServerSetupFeature>
    @State private var isShowingLocalTailscaleHelp = false

    init(
        store: StoreOf<ServerSetupFeature>
    ) {
        self._store = ObservedObject(wrappedValue: store)
    }

    var body: some View {
        SetupContainerView(title: "Power up \(AppEnvironment.shared.appName)") {
            localForm
            footer
        }
        .task {
            await store.send(.task).finish()
        }
    }

    private var localForm: some View {
        Form {
            Section {
                Toggle(isOn: serverEnabledBinding) {
                    Text("Run local server (optional)")
                }
                .toggleStyle(.switch)

                LabeledContent {
                    HStack() {
                        TextField("", text: portBinding)
                            .submitLabel(.done)
                            #if os(iOS)
                                .keyboardType(.numberPad)
                            #endif

                        if store.localPort != store.defaultLocalPortString {
                            Button("Set default") {
                                store.send(.setLocalPort(store.defaultLocalPortString))
                            }
                            .font(.caption)
                            .controlSize(.small)
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 4)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("Port")

                        Button {
                            isShowingLocalTailscaleHelp.toggle()
                        } label: {
                            Image(systemName: "questionmark.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.hierarchical)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Tailscale serve help")
                        .help(store.remoteHelpCommand)
                        .popover(isPresented: $isShowingLocalTailscaleHelp) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Expose your local \(AppEnvironment.shared.appName) server via HTTPS with Tailscale Serve.")
                                    .font(.headline)

                                Text(store.remoteHelpCommand)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)

                                Button {
                                    copyToPasteboard(store.remoteHelpCommand)
                                    isShowingLocalTailscaleHelp = false
                                } label: {
                                    Label("Copy command", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(16)
                            .frame(minWidth: 260)
                        }
                    }
                }

                HStack(spacing: 8) {
                    localStatusIndicator

                    Spacer()

                    Button("Apply") { store.send(.applyChanges) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!store.canSubmitLocalChanges)
                }
                .animation(.easeInOut(duration: 0.2), value: store.connectionView.status)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("We recommend Tailscale to access your \(AppEnvironment.shared.appName) server from iPhone, iPad or another Mac.")
                        .foregroundStyle(.secondary)
                    Text("Protect it with a zero-config VPN that’s secure, encrypted, and easy to use.")
                        .foregroundStyle(.secondary)
                    Link("Download Tailscale", destination: URL(string: "https://tailscale.com/download")!)
                }

            }
        }
        .styledForm()
    }

    private var serverEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.isServerEnabled },
            set: { newValue in
                store.send(.setServerEnabled(newValue))
            }
        )
    }

    private var portBinding: Binding<String> {
        Binding(
            get: { store.localPort },
            set: { newValue in
                store.send(.setLocalPort(newValue))
            }
        )
    }

    @ViewBuilder
    private var localStatusIndicator: some View {
        switch store.connectionView.status {
        case .idle:
            Label("Server is stopped", systemImage: "pause.circle.fill")
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        case .connecting:
            HStack(spacing: 6) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Starting server…")
                    .foregroundStyle(.secondary)
            }
            .contentTransition(.opacity)
        case .disconnecting:
            HStack(spacing: 6) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Stopping server…")
                    .foregroundStyle(.secondary)
            }
            .contentTransition(.opacity)
        case .connected:
            Label("Server is running ✨", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .contentTransition(.opacity)
        case .error:
            VStack(alignment: .leading, spacing: 4) {
                if let primary = localPrimaryErrorText {
                    Label(primary, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
                if let detail = localDetailedErrorText {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .contentTransition(.opacity)
        }
    }

    private var footer: some View {
        SetupFooterView {
            SetupFooterText("This Mac will host the local \(AppEnvironment.shared.appName) brain, so your iPhone or another Mac can talk to it directly — no cloud needed.")
        }
    }

    private var localConnectionError: RealtimeServerFeature.TransitionFailure? {
        store.localConnectionError
    }

    private var localPrimaryErrorText: String? {
        guard let error = localConnectionError else { return nil }
        return userFacingLocalError(error, attemptedPort: store.lastAttemptPort)
    }

    private var localDetailedErrorText: String? {
        guard let error = localConnectionError else { return nil }
        guard let detail = error.detail?.trimmingCharacters(in: .whitespacesAndNewlines), detail.isEmpty == false else {
            return nil
        }
        if detail == localPrimaryErrorText { return nil }
        return detail
    }

    private func userFacingLocalError(
        _ error: RealtimeServerFeature.TransitionFailure,
        attemptedPort: Int?
    ) -> String {
        let currentPort: Int =
            attemptedPort
            ?? Int(store.localPort)
            ?? store.appliedServerPort

        if let detail = error.detail, detail.isEmpty == false {
            return detail
        }

        if error.domain == "NIOCore.IOError" || error.domain == NSPOSIXErrorDomain {
            switch error.code {
            case Int(EADDRINUSE):
                return "Port \(currentPort) is already in use. Quit the other \(AppEnvironment.shared.appName) instance or change the port."
            case Int(EPERM):
                return "Operation not permitted for port \(currentPort). Try a port above 1024 or adjust permissions/firewall."
            case Int(EACCES):
                return "Permission denied for port \(currentPort). Try a port above 1024."
            case Int(ECONNREFUSED):
                return "Connection refused. The server on port \(currentPort) didn’t accept connections."
            case Int(ETIMEDOUT):
                return "Timed out while trying to connect to port \(currentPort)."
            default:
                break
            }
        }

        return error.message
    }
}

private func copyToPasteboard(_ value: String) {
    #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    #elseif os(iOS)
        UIPasteboard.general.string = value
    #endif
}
