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
    @State private var isShowingPasswordHelp = false
    @State private var isShowingRotateAlert = false

    init(
        store: StoreOf<ServerSetupFeature>
    ) {
        self._store = ObservedObject(wrappedValue: store)
    }

    var body: some View {
        SetupContainerView(title: "Power up \(AppEnvironment.shared.appName)") {
            localForm
            #if os(macOS)
                footer
            #endif
        }
        .task {
            await store.send(.task).finish()
        }
        .alert(passwordAlertTitle, isPresented: $isShowingRotateAlert) {
            Button("Cancel", role: .cancel) {}
            Button(passwordAlertActionTitle, role: .destructive) {
                store.send(.applyChanges)
            }
        } message: {
            Text("This will disconnect all currently connected devices.")
        }
    }

    private var localForm: some View {
        Form {
            Section {
                Toggle(isOn: serverEnabledBinding) {
                    Text("Run local server (optional)")
                }
                .toggleStyle(.switch)

                portField

                passwordField

                HStack(spacing: 8) {
                    localStatusIndicator

                    Spacer()

                    Button("Apply") { handleApplyTapped() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!store.canSubmitLocalChanges)
                }
                .animation(.easeInOut(duration: 0.2), value: store.connectionView.status)
            } footer: {
                if store.isServerEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        footerTailscale
                        footerOther
                    }
                }
            }

            #if os(iOS)
                Section(footer: footer) {
                    EmptyView()
                }
            #endif
        }
        .styledForm()
    }

    private var footerTailscale: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Tailscale")
                .font(.caption)
                .fontWeight(.bold)
                .foregroundStyle(.secondary)
            Text(
                "We recommend Tailscale to access your \(AppEnvironment.shared.appName) server from your iPhone, iPad, or another Mac."
            )
            .foregroundStyle(.secondary)
            Text("Protect it with a zero-config VPN that’s secure, encrypted, and easy to use.")
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(
                    "Expose your local \(AppEnvironment.shared.appName) server via HTTPS with Tailscale Serve."
                )
                .foregroundStyle(.secondary)
                Button {
                    copyToPasteboard(store.remoteHelpCommand)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy Tailscale serve command")
            }
            Link("Tailscale setup guide", destination: AppEnvironment.shared.tailscaleHelpLink)
                .font(.footnote)
        }
    }

    private var footerOther: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Other options")
                .font(.caption)
                .fontWeight(.bold)
                .foregroundStyle(.secondary)
            HStack(spacing: 2) {
                Text("Valdis server runs on localhost:")
                    .foregroundStyle(.secondary)
                Text(verbatim: "127.0.0.1:\(store.appliedServerPort)")
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text("To access it from your iPhone, iPad, or another Mac, expose this endpoint on your network using any method you prefer.")
                .foregroundStyle(.secondary)
        }
    }

    private var portField: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Port", text: portBinding)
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
                        Text(
                            "Expose your local \(AppEnvironment.shared.appName) server via HTTPS with Tailscale Serve."
                        )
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
    }

    private var passwordField: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField("Server password (optional)", text: passwordBinding)
                    .privacySensitive()
                    #if !os(macOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    #endif

                if showClearButton {
                    Button {
                        store.send(.setLocalPassword(""))
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear password")
                }

                Button("Generate") {
                    store.send(.generatePassword)
                }
                .buttonStyle(.bordered)

                if showCopyButton {
                    Button("Copy") {
                        copyToPasteboard(store.appliedPassword)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    isShowingPasswordHelp.toggle()
                } label: {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Server password help")
                .popover(isPresented: $isShowingPasswordHelp) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Optional. Adds an extra lock on top of Tailscale.")
                        Text("If your Tailscale network is private (only your devices), you can leave it empty.")
                    }
                    .padding(16)
                    .frame(minWidth: 260)
                }
            }
        }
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

    private var passwordBinding: Binding<String> {
        Binding(
            get: { store.localPassword },
            set: { newValue in
                store.send(.setLocalPassword(newValue))
            }
        )
    }

    private var showClearButton: Bool {
        store.localPassword.isEmpty == false || store.appliedPassword.isEmpty == false
    }

    private var showCopyButton: Bool {
        store.appliedPassword.isEmpty == false
    }

    private var isClearingPassword: Bool {
        store.appliedPassword.isEmpty == false && store.localPassword.isEmpty
    }

    private var passwordAlertTitle: String {
        isClearingPassword ? "Clear server password?" : "Change server password?"
    }

    private var passwordAlertActionTitle: String {
        isClearingPassword ? "Clear" : "Change"
    }

    private func handleApplyTapped() {
        let hasExistingPassword = store.appliedPassword.isEmpty == false
        let passwordChanged = store.localPassword != store.appliedPassword
        if hasExistingPassword && passwordChanged {
            isShowingRotateAlert = true
            return
        }
        store.send(.applyChanges)
    }

    @ViewBuilder
    private var localStatusIndicator: some View {
        switch store.connectionView.status {
        case .idle:
            if let primary = localPrimaryErrorText {
                VStack(alignment: .leading, spacing: 4) {
                    Label(primary, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                    if let detail = localDetailedErrorText {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentTransition(.opacity)
            } else {
                Label("Server is stopped", systemImage: "pause.circle.fill")
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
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
        #if os(iOS)
            SetupFormFooterView {
                SetupFooterText(
                    "This Mac will host the local \(AppEnvironment.shared.appName) brain, so your iPhone or another Mac can talk to it directly — no cloud needed."
                )
            }
        #else
            SetupFooterView {
                SetupFooterText(
                    "This Mac will host the local \(AppEnvironment.shared.appName) brain, so your iPhone or another Mac can talk to it directly — no cloud needed."
                )
            }
        #endif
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
                return
                    "Port \(currentPort) is already in use. Quit the other \(AppEnvironment.shared.appName) instance or change the port."
            case Int(EPERM):
                return
                    "Operation not permitted for port \(currentPort). Try a port above 1024 or adjust permissions/firewall."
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
