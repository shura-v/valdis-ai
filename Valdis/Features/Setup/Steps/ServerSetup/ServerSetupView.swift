//
//  ServerSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import Foundation
import SwiftUI

#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

private enum ServerDefaults {
    static var defaultPort: Int { ProviderDefaults.Transport.Realtime.defaultPort }

    static func remoteHelpCommand(port: Int) -> String {
        "tailscale serve --bg --https \(port) 127.0.0.1:\(port)"
    }
}

struct ServerSetupView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case local
        case remote

        var id: String { rawValue }
    }

    enum RemoteStatus {
        case idle
        case checking
        case ok
        case fail
    }

    @Binding var isValid: Bool
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var realtimeConnection: RealtimeServerConnectionContext

    @State private var mode: Mode = .local
    @State private var localPort: String = ""
    @State private var remoteHost: String = ""
    @State private var remotePort: String = ""
    @State private var remoteStatus: RemoteStatus = .idle
    @State private var remoteError: String?
    @State private var isShowingLocalTailscaleHelp = false
    @State private var isShowingRemoteTailscaleHelp = false

    private var defaultLocalPort: Int { ServerDefaults.defaultPort }
    private var defaultLocalPortString: String { String(defaultLocalPort) }
    private var appliedServerPort: Int {
        if deps.settings.isUsingLocalRealtimeServer {
            return deps.settings.realtimeLocalServerPort
        }
        return deps.settings.realtimeRemoteServerPort
    }
    private var remoteHelpCommand: String { ServerDefaults.remoteHelpCommand(port: appliedServerPort) }

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupContainerTitle("Realtime server")

            if showsModePicker {
                modePicker
                    .padding(.horizontal)
                    .padding(.top, 16)
            }

            Group {
                switch mode {
                case .local:
                    localForm
                case .remote:
                    remoteForm
                }
            }
            .animation(.easeInOut(duration: 0.2), value: mode)

            Spacer()

            footer
        }
        .onAppear(perform: bootstrap)
        .onChange(of: realtimeConnection.status) { _, _ in
            refreshValidity()
        }
    }

    @ViewBuilder
    private var modePicker: some View {
        #if os(iOS)
            EmptyView()
        #else
            Picker("Server mode", selection: $mode) {
                Text("On this device").tag(Mode.local)
                Text("Remote Mac").tag(Mode.remote)
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, newValue in
                handleModeChange(newValue)
            }
        #endif
    }

    private var localForm: some View {
        StyledForm {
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
                                Text("Expose your local Realtime server via HTTPS with Tailscale Serve.")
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

                VStack(alignment: .leading, spacing: 6) {
                    Text("We recommend Tailscale to access your Realtime server from iPhone, iPad or another Mac.")
                        .foregroundStyle(.secondary)
                    Text("Protect it with a zero-config VPN that’s secure, encrypted, and easy to use.")
                        .foregroundStyle(.secondary)
                    Link("Download Tailscale", destination: URL(string: "https://tailscale.com/download")!)
                }
                .padding(.top, 8)
            }
        }
        .onChange(of: localPort) { _, _ in
            refreshValidity()
        }
    }

    private var remoteForm: some View {
        StyledForm {
            Section {
                TextField("Server host", text: $remoteHost)
                    .submitLabel(.next)
                    .disableAutocorrection(true)
                    #if os(iOS)
                        .autocapitalization(.none)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: remoteHost) { oldValue, newValue in
                        if sanitizeHost(oldValue) != sanitizeHost(newValue) {
                            resetRemoteStatus()
                        }
                    }

                TextField("Port", text: $remotePort)
                    .submitLabel(.done)
                    #if os(iOS)
                        .keyboardType(.numberPad)
                    #endif
                    .onChange(of: remotePort) { oldValue, newValue in
                        let filtered = newValue.filter { $0.isNumber }
                        if filtered != newValue {
                            remotePort = filtered
                        }
                        if filtered != oldValue.filter({ $0.isNumber }) {
                            resetRemoteStatus()
                        }
                    }

                HStack(spacing: 8) {
                    Group {
                        switch remoteStatus {
                        case .idle:
                            EmptyView()
                        case .checking:
                            ProgressView()
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                            Text("Checking if server is awake…")
                                .foregroundStyle(.secondary)
                        case .ok:
                            Label("Server is awake ✨", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .fail:
                            Label(remoteFailureMessage, systemImage: "xmark.octagon.fill")
                                .foregroundStyle(.red)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: remoteStatus)

                    Spacer()

                    Button("Poke") {
                        Task { await checkRemoteServer() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(remoteStatus == .checking || sanitizedRemoteHost.isEmpty || remotePort.isEmpty)
                }
            }
        }
        .onChange(of: remoteStatus) { _, _ in
            refreshValidity()
        }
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

    @ViewBuilder
    private var footer: some View {
        switch mode {
        case .local:
            SetupFooterView {
                SetupFooterText("\(AppEnvironment.shared.appName) will run the Realtime server locally.")
                SetupFooterText("Choose a free port if \(defaultLocalPort) is taken.")
            }
        case .remote:
            SetupFooterView {
                SetupFooterText("Keep \(AppEnvironment.shared.appName) running on a Mac and expose its Realtime server.")
                SetupFooterText("Enter its IP or hostname and port, then tap “Poke”.")
            }
        }
    }

    // MARK: - Lifecycle
    @MainActor
    private func bootstrap() {
        let usingLocal = deps.settings.isUsingLocalRealtimeServer
        let resolvedMode: Mode = usingLocal ? .local : .remote
        mode = resolvedMode
        localPort = String(deps.settings.realtimeLocalServerPort)
        remoteHost = deps.settings.realtimeRemoteServerHost
        remotePort = String(deps.settings.realtimeRemoteServerPort)

        handleModeChange(resolvedMode)

        if resolvedMode == .remote, !remoteHost.isEmpty {
            Task { await checkRemoteServer() }
        } else {
            refreshValidity()
        }
    }

    @MainActor
    private func handleModeChange(_ mode: Mode) {
        switch mode {
        case .local:
            remoteStatus = .idle
            remoteError = nil
        case .remote:
            break
        }
        refreshValidity()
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

    private var sanitizedRemoteHost: String {
        sanitizeHost(remoteHost)
    }

    private var remoteFailureMessage: String {
        if let remoteError, !remoteError.isEmpty {
            return "No response from server. \(remoteError)"
        }
        return "No response from server."
    }

    private var baseValidity: Bool {
        switch mode {
        case .local:
            return validateLocalPort() != nil && realtimeConnection.status == .connected
        case .remote:
            return remoteStatus == .ok
        }
    }

    private var hasPendingChanges: Bool {
        switch mode {
        case .local:
            return hasPendingLocalChanges
        case .remote:
            return hasPendingRemoteChanges
        }
    }

    private var hasPendingLocalChanges: Bool {
        guard let port = validateLocalPort() else { return true }
        return !deps.settings.isUsingLocalRealtimeServer
            || deps.settings.realtimeLocalServerPort != port
    }

    private var hasPendingRemoteChanges: Bool {
        guard let port = Int(remotePort), (1...65535).contains(port) else { return true }
        let host = sanitizedRemoteHost
        return deps.settings.isUsingLocalRealtimeServer
            || deps.settings.realtimeRemoteServerHost != host
            || deps.settings.realtimeRemoteServerPort != port
    }

    private var showsModePicker: Bool {
        #if os(iOS)
            return false
        #else
            return true
        #endif
    }

    @MainActor
    private func refreshValidity() {
        isValid = baseValidity && !hasPendingChanges
    }

    @MainActor
    private func applyChanges() {
        switch mode {
        case .local:
            let portToStore = storageLocalPortValue()
            persistLocalConfiguration(port: portToStore)
            realtimeConnection.retry()
            refreshValidity()
        case .remote:
            let host = sanitizedRemoteHost
            let portToStore = storageRemotePortValue()
            persistRemoteConfiguration(host: host, port: portToStore)
            refreshValidity()
        }
    }

    private func userFacingLocalError(_ error: Error, attemptedPort: Int?) -> String {
        let ns = error as NSError
        let currentPort: Int =
            attemptedPort
            ?? Int(localPort)
            ?? deps.settings.realtimeLocalServerPort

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

    @MainActor
    private func checkRemoteServer() async {
        remoteStatus = .checking
        remoteError = nil

        let host = sanitizedRemoteHost
        if remoteHost != host {
            remoteHost = host
        }
        persistRemoteConfiguration(host: host, port: storageRemotePortValue())

        guard !host.isEmpty else {
            remoteStatus = .fail
            remoteError = "Remote host is empty"
            refreshValidity()
            return
        }

        guard let port = Int(remotePort), (1...65535).contains(port) else {
            remoteStatus = .fail
            remoteError = "Port must be between 1 and 65535"
            refreshValidity()
            return
        }

        guard let url = makeRealtimeURL(host: host, port: port) else {
            remoteStatus = .fail
            remoteError = "Endpoint is incomplete"
            refreshValidity()
            return
        }

        do {
            try await ping(url: url)
            guard !Task.isCancelled else { return }
            remoteStatus = .ok
            remoteError = nil
            applyChanges()
        } catch {
            remoteStatus = .fail
            remoteError = error.localizedDescription
            refreshValidity()
        }
    }

    private func storageLocalPortValue() -> Int {
        if let valid = validateLocalPort() {
            return valid
        }
        return Int(localPort) ?? 0
    }

    private func storageRemotePortValue() -> Int {
        Int(remotePort) ?? 0
    }

    @MainActor
    private func persistLocalConfiguration(port: Int) {
        deps.settings.isUsingLocalRealtimeServer = true
        deps.settings.realtimeLocalServerPort = port
    }

    @MainActor
    private func persistRemoteConfiguration(host: String, port: Int) {
        deps.settings.isUsingLocalRealtimeServer = false
        deps.settings.realtimeRemoteServerHost = host
        deps.settings.realtimeRemoteServerPort = port
    }

    @MainActor
    private func resetRemoteStatus() {
        remoteStatus = .idle
        remoteError = nil
        refreshValidity()
    }

    private func makeRealtimeURL(host raw: String, port: Int) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parseTarget = trimmed.contains("://") ? trimmed : ("placeholder://" + trimmed)
        guard let parsed = URLComponents(string: parseTarget) else { return nil }

        let host = parsed.host ?? trimmed
        guard !host.isEmpty else { return nil }

        let path = parsed.path
        let embeddedPort = parsed.port

        let local = isLocalHost(host)
        let finalScheme = local ? "ws" : "wss"
        let finalPort = embeddedPort ?? port

        var comps = URLComponents()
        comps.scheme = finalScheme
        comps.host = host
        comps.port = finalPort
        comps.path = joinedPath(path, "/api/v1/realtime")

        return comps.url
    }

    private func joinedPath(_ lhs: String, _ rhs: String) -> String {
        if lhs.isEmpty { return rhs }
        if rhs.isEmpty { return lhs }
        let lhsEndsWithSlash = lhs.hasSuffix("/")
        let rhsStartsWithSlash = rhs.hasPrefix("/")
        if lhsEndsWithSlash && rhsStartsWithSlash { return lhs + rhs.dropFirst() }
        if !lhsEndsWithSlash && !rhsStartsWithSlash { return lhs + "/" + rhs }
        return lhs + rhs
    }

    private func isLocalHost(_ host: String) -> Bool {
        switch host {
        case "localhost", "127.0.0.1", "0.0.0.0":
            return true
        default:
            return false
        }
    }

    private func sanitizeHost(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func ping(url: URL) async throws {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        let task = session.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        try await withTimeout(seconds: 4) {
            try await sendPingAsync(task: task)
        }
    }

    private func withTimeout<T>(seconds: Double, _ op: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                throw URLError(.timedOut)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func sendPingAsync(task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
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
