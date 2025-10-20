//
//  ServerSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import Foundation
import SwiftUI

private enum ServerDefaults {
    static var defaultPort: Int { ProviderDefaults.LLM.ServerBacked.defaultPort }

    static func remoteHelpCommand(port: Int) -> String {
        "tailscale serve --bg --https \(port) 127.0.0.1:\(port)"
    }
}

struct ServerSetupView: View {
    @Binding var isValid: Bool
    @EnvironmentObject private var settings: AppSettings

    @State private var localPort: String = ""
    @State private var isShowingLocalTailscaleHelp = false
    @State private var connectionStatus: RealtimeServerConnectionContext.Status = .idle
    @State private var lastConnectionError: Error?
    @State private var lastAttemptPort: Int?

    private var defaultLocalPort: Int { ServerDefaults.defaultPort }
    private var defaultLocalPortString: String { String(defaultLocalPort) }
    private var appliedServerPort: Int {
        settings.realtimeLocalServerPort
    }
    private var remoteHelpCommand: String { ServerDefaults.remoteHelpCommand(port: appliedServerPort) }

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView(title: "\(AppEnvironment.shared.appName) server") {
            localForm
            footer
        }
        .onAppear(perform: bootstrap)
    }

    private var localForm: some View {
        Form {
            Section {
                LabeledContent {
                    HStack() {
                        TextField("", text: $localPort)
                            .submitLabel(.done)
                            #if os(iOS)
                                .keyboardType(.numberPad)
                            #endif
                            .onChange(of: localPort) { _, new in
                                localPort = new.filter { $0.isNumber }
                            }

                        if localPort != defaultLocalPortString {
                            Button("Set default") {
                                localPort = defaultLocalPortString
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
                        .help(remoteHelpCommand)
                        .popover(isPresented: $isShowingLocalTailscaleHelp) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Expose your local \(AppEnvironment.shared.appName) server via HTTPS with Tailscale Serve.")
                                    .font(.headline)

                                Text(remoteHelpCommand)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)

                                Button {
                                    copyToPasteboard(remoteHelpCommand)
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

                    Button("Apply") { applyChanges() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSubmitLocal)
                }
                .animation(.easeInOut(duration: 0.2), value: connectionStatus)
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
        .onChange(of: localPort) { _, _ in
            refreshValidity()
        }
        .styledForm()
    }

    @ViewBuilder
    private var localStatusIndicator: some View {
        switch connectionStatus {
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
            SetupFooterText("\(AppEnvironment.shared.appName) will run the server locally.")
            SetupFooterText("Choose a free port if \(defaultLocalPort) is taken.")
        }
    }

    // MARK: - Lifecycle
    @MainActor
    private func bootstrap() {
        localPort = String(settings.realtimeLocalServerPort)
        markConnectionReady(port: settings.realtimeLocalServerPort)
    }

    private var canSubmitLocal: Bool {
        if connectionStatus == .connecting || connectionStatus == .disconnecting { return false }
        return hasPendingLocalChanges || connectionStatus == .error
    }

    private var localConnectionError: Error? {
        connectionStatus == .error ? lastConnectionError : nil
    }

    private var localPrimaryErrorText: String? {
        guard let error = localConnectionError else { return nil }
        return userFacingLocalError(error, attemptedPort: lastAttemptPort)
    }

    private var localDetailedErrorText: String? {
        guard let error = localConnectionError else { return nil }
        let nsError = error as NSError

        if let localized = (error as? LocalizedError)?.errorDescription,
            !localized.isEmpty,
            localized != localPrimaryErrorText
        {
            return localized
        }

        let detailed = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if detailed.isEmpty || detailed == localPrimaryErrorText { return nil }

        return detailed
    }

    private var baseValidity: Bool {
        return validateLocalPort() != nil && connectionStatus == .connected
    }

    private var hasPendingChanges: Bool {
        return hasPendingLocalChanges
    }

    private var hasPendingLocalChanges: Bool {
        guard let port = validateLocalPort() else { return true }
        return settings.realtimeLocalServerPort != port
    }

    @MainActor
    private func refreshValidity() {
        isValid = baseValidity && !hasPendingChanges
    }

    @MainActor
    private func applyChanges() {
        let portToStore = storageLocalPortValue()
        persistLocalConfiguration(port: portToStore)
        simulateConnectionRestart(port: portToStore)
    }

    private func userFacingLocalError(_ error: Error, attemptedPort: Int?) -> String {
        let ns = error as NSError
        let currentPort: Int =
            attemptedPort
            ?? Int(localPort)
            ?? settings.realtimeLocalServerPort

        if let desc = (error as? LocalizedError)?.errorDescription, !desc.isEmpty {
            return desc
        }

        if ns.domain == "NIOCore.IOError" {
            switch ns.code {
            case Int(EADDRINUSE):
                return "Port \(currentPort) is already in use. Quit the other \(AppEnvironment.shared.appName) instance or change the port."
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

        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case Int(EADDRINUSE):
                return "Port \(currentPort) is already in use. Quit the other \(AppEnvironment.shared.appName) instance or change the port."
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

        return ns.localizedDescription
    }

    private func validateLocalPort() -> Int? {
        return validateLocalPort(from: localPort)
    }

    private func validateLocalPort(from string: String) -> Int? {
        guard let port = Int(string), (1...65535).contains(port) else { return nil }
        return port
    }

    private func storageLocalPortValue() -> Int {
        if let valid = validateLocalPort() {
            return valid
        }
        return Int(localPort) ?? 0
    }

    @MainActor
    private func persistLocalConfiguration(port: Int) {
        settings.canUseLocalRealtimeServer = true
        settings.realtimeLocalServerPort = port
    }
}

// MARK: - Placeholder connection handling

private extension ServerSetupView {
    @MainActor
    func markConnectionReady(port: Int) {
        connectionStatus = .connected
        lastAttemptPort = port
        lastConnectionError = nil
        refreshValidity()
    }

    @MainActor
    func simulateConnectionRestart(port: Int) {
        connectionStatus = .connecting
        lastAttemptPort = port
        lastConnectionError = nil
        refreshValidity()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            connectionStatus = .connected
            lastAttemptPort = port
            lastConnectionError = nil
            refreshValidity()
        }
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
