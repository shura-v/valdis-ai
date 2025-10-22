//
//  ServerSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import ComposableArchitecture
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
    private let settingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var realtimeConnection: RealtimeServerConnectionContext

    @AppStorage(
        DefaultsKey<Bool>.isLocalRealtimeServerEnabled.rawValue,
        store: .appSettings
    )
    private var storedIsServerEnabled = false

    @AppStorage(
        DefaultsKey<Int>.realtimeLocalServerPort.rawValue,
        store: .appSettings
    )
    private var storedLocalServerPort = ServerDefaults.defaultPort

    @State private var isServerEnabled = false
    @State private var hasBootstrapped = false
    @State private var localPort: String = ""
    @State private var isShowingLocalTailscaleHelp = false

    private var defaultLocalPort: Int { ServerDefaults.defaultPort }
    private var defaultLocalPortString: String { String(defaultLocalPort) }
    private var appliedServerPort: Int { storedLocalServerPort }
    private var remoteHelpCommand: String { ServerDefaults.remoteHelpCommand(port: appliedServerPort) }

    init(
        settingsStore: StoreOf<AppSettingsFeature>,
        isValid: Binding<Bool> = .constant(true)
    ) {
        self.settingsStore = settingsStore
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView(title: "Power up \(AppEnvironment.shared.appName)") {
            localForm
            footer
        }
        .onAppear(perform: bootstrap)
        .onChange(of: storedIsServerEnabled) { _, newValue in
            isServerEnabled = newValue
            refreshValidity()
        }
        .onChange(of: storedLocalServerPort) { _, newValue in
            guard hasBootstrapped else { return }
            localPort = String(newValue)
            refreshValidity()
        }
        .onChange(of: realtimeConnection.status) { _, _ in
            refreshValidity()
        }
        .onChange(of: isServerEnabled) { _, newValue in
            handleServerEnabledToggle(newValue)
        }
    }

    private var localForm: some View {
        Form {
            Section {
                Toggle(isOn: $isServerEnabled) {
                    Text("Run local server (optional)")
                }
                .toggleStyle(.switch)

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
                .animation(.easeInOut(duration: 0.2), value: realtimeConnection.status)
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
        switch realtimeConnection.status {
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

    // MARK: - Lifecycle
    @MainActor
    private func bootstrap() {
        isServerEnabled = storedIsServerEnabled
        localPort = String(storedLocalServerPort)
        refreshValidity()
        hasBootstrapped = true
    }

    private var canSubmitLocal: Bool {
        if realtimeConnection.status == .connecting || realtimeConnection.status == .disconnecting { return false }
        return hasPendingLocalChanges || realtimeConnection.status == .error
    }

    private var localConnectionError: Error? {
        realtimeConnection.status == .error ? realtimeConnection.lastError : nil
    }

    private var localPrimaryErrorText: String? {
        guard let error = localConnectionError else { return nil }
        return userFacingLocalError(error, attemptedPort: realtimeConnection.lastAttemptPort)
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
        guard isServerEnabled else { return true }
        return validateLocalPort() != nil && realtimeConnection.status == .connected
    }

    private var hasPendingChanges: Bool {
        if storedIsServerEnabled != isServerEnabled { return true }
        guard isServerEnabled else { return false }
        return hasPendingLocalChanges
    }

    private var hasPendingLocalChanges: Bool {
        guard let port = validateLocalPort() else { return true }
        return storedLocalServerPort != port
    }

    @MainActor
    private func refreshValidity() {
        isValid = baseValidity && !hasPendingChanges
    }

    @MainActor
    private func applyChanges() {
        let portToStore = storageLocalPortValue()
        persistLocalConfiguration(port: portToStore)
        if isServerEnabled {
            realtimeConnection.retry()
        }
    }

    @MainActor
    private func handleServerEnabledToggle(_ newValue: Bool) {
        guard hasBootstrapped else { return }

        if storedIsServerEnabled != newValue {
            storedIsServerEnabled = newValue
            Task { @MainActor in
                await settingsStore.send(.setLocalRealtimeServerEnabled(newValue))
            }
        }

        if newValue {
            realtimeConnection.retry()
        }

        refreshValidity()
    }

    private func userFacingLocalError(_ error: Error, attemptedPort: Int?) -> String {
        let ns = error as NSError
        let currentPort: Int =
            attemptedPort
            ?? Int(localPort)
            ?? storedLocalServerPort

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
        Task { @MainActor in
            storedIsServerEnabled = isServerEnabled
            storedLocalServerPort = port
            await settingsStore.send(.setLocalRealtimeServerEnabled(isServerEnabled))
            await settingsStore.send(.setRealtimeLocalServerPort(port))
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
